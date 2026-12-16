import CDesktopActions
import Foundation
import Synchronization

/// The Rust mutex protects reducer state; Swift owns only this native lifetime.
package final class ActionExecutionContext: @unchecked Sendable {
  package enum Prerequisite: String, Decodable {
    case accessibility
    case syntheticKeyEvents = "synthetic-key-events"
    case startSystemEvents = "start-system-events"
    case automation
    case screenRecording = "screen-recording"
  }

  package struct Next: Decodable {
    package let id: UInt64
    private let nativeStep: ActionStep.Projection
    package var step: ActionStep { nativeStep.step }
    package let prerequisites: [Prerequisite]

    private enum CodingKeys: String, CodingKey {
      case id, prerequisites
      case nativeStep = "step"
    }
  }
  package struct Report: Decodable {
    // The reducer already validated each attempt and produced the final result.
    private let nativeOutcome: ActionExecutionReport.Projection
    package var outcome: ActionExecutionReport { .init(projection: nativeOutcome) }
    package let notifyAutomationDenied: Bool
    package let automationErrorNumber: Int?

    private enum CodingKeys: String, CodingKey {
      case nativeOutcome = "outcome"
      case notifyAutomationDenied, automationErrorNumber
    }
  }
  package struct NativeDiagnostic: Sendable {
    package let isWarning: Bool
    package let message: String
  }
  package typealias NativeOutcome = (result: ActionResult?, diagnostic: NativeDiagnostic?)

  private let owner: OpaquePointer
  package convenience init(action: ActionRequest) {
    do {
      try self.init(data: JSONEncoder().encode(action.validationInput), kind: 0)
    } catch { preconditionFailure("Native action run input mismatch: \(error)") }
  }
  package convenience init(plan: ActionPlan) {
    do { try self.init(data: JSONEncoder().encode(plan.steps), kind: 1) } catch {
      preconditionFailure("Native action run plan mismatch: \(error)")
    }
  }
  private init(data: Data, kind: UInt32) throws {
    guard
      let value = data.withUnsafeBytes({ bytes in
        desktop_actions_run_create(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, 0, kind)
      })
    else { throw ActionCodecError.invalidData("Native action run could not be created.") }
    owner = value
  }
  deinit { desktop_actions_run_destroy(owner) }
  package func next() -> Next? {
    do {
      return try RustActionJSON.decode(
        Next?.self, from: desktop_actions_run_next(owner))
    } catch { preconditionFailure("Native action run sequencing mismatch: \(error)") }
  }
  package func performNativeStep(id: UInt64) -> NativeOutcome {
    dispatchNativeStep { storage in
      desktop_actions_macos_perform_step(
        owner, id, storage, { _ in Task.isCancelled ? 0 : 1 }, Self.receiveDiagnostic)
    }
  }

  @MainActor
  package func performApplicationLaunch(id: UInt64) async throws(CancellationError)
    -> NativeOutcome
  {
    if Task.isCancelled { throw CancellationError() }
    let request = ApplicationLaunchRequest()
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard request.begin(continuation) else { return }
        let context = Unmanaged.passRetained(request).toOpaque()
        let status = desktop_actions_macos_begin_application_launch(
          owner, id, context, { _ in Task.isCancelled ? 0 : 1 },
          completeApplicationLaunch, releaseApplicationLaunch)
        switch status {
        case 0: break
        case 3: request.finish(nil)
        default: request.finish(Self.nativeDispatchFailure(status))
        }
      }
    } onCancel: {
      request.finish(nil)
    }
    guard let outcome, !Task.isCancelled else { throw CancellationError() }
    return outcome
  }

  package func performSubprocessStep(id: UInt64) async throws(CancellationError) -> NativeOutcome {
    try await MacOSSubprocess.runOnWorker { control in
      self.dispatchNativeStep { storage in
        desktop_actions_macos_perform_subprocess_step(
          self.owner, id, control, storage, Self.receiveDiagnostic)
      }
    }
  }

  // The callback is synchronous. Copy the diagnostic before returning to Rust.
  private static let receiveDiagnostic: DesktopActionsNativeDiagnostic = {
    context, warning, bytes, count in
    context?.assumingMemoryBound(to: NativeDiagnostic?.self).pointee = .init(
      isWarning: warning != 0,
      message: String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    )
  }

  private func dispatchNativeStep(
    _ perform: (UnsafeMutableRawPointer) -> UInt32
  ) -> NativeOutcome {
    var diagnostic: NativeDiagnostic?
    let status = withUnsafeMutablePointer(to: &diagnostic) { storage in
      perform(UnsafeMutableRawPointer(storage))
    }
    guard status == 0 else {
      return Self.nativeDispatchFailure(status, diagnostic: diagnostic)
    }
    return (nil, diagnostic)
  }

  private static func nativeDispatchFailure(_ status: UInt32, diagnostic: NativeDiagnostic? = nil)
    -> NativeOutcome
  {
    let reason =
      diagnostic?.message
      ?? (status == 1 ? "invalid native instruction" : "native dispatch is unavailable")
    return (.failure(.internalError("Native action step failed: \(reason)")), nil)
  }

  /// A nil result records the native outcome already held by this run.
  package func record(_ result: ActionResult?, id: UInt64, duration: Duration) {
    let seconds = ActionAttempt.wireSeconds(duration)
    guard let result else {
      let status = desktop_actions_run_record(owner, id, nil, 0, seconds, 1)
      precondition(status == 0, "Native action run rejected its staged outcome")
      return
    }
    do {
      let data = try JSONEncoder().encode(result.projection)
      let status = data.withUnsafeBytes { bytes in
        desktop_actions_run_record(
          owner, id, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, seconds, 1)
      }
      precondition(status == 0, "Native action run rejected its outstanding result")
    } catch { preconditionFailure("Native action result facade mismatch: \(error)") }
  }
  package func report() -> Report {
    do {
      return try RustActionJSON.decode(Report.self, from: desktop_actions_run_report(owner))
    } catch { preconditionFailure("Native action outcome facade mismatch: \(error)") }
  }
}

// AppKit can complete and release the request on a concurrent queue.
func completeApplicationLaunch(
  _ context: UnsafeMutableRawPointer?, _ warning: UInt32, _ bytes: UnsafePointer<UInt8>?,
  _ count: Int
) {
  guard let context else { return }
  let diagnostic = bytes.map {
    ActionExecutionContext.NativeDiagnostic(
      isWarning: warning != 0,
      message: String(decoding: UnsafeBufferPointer(start: $0, count: count), as: UTF8.self))
  }
  Unmanaged<ApplicationLaunchRequest>.fromOpaque(context).takeUnretainedValue()
    .finish((nil, diagnostic))
}

func releaseApplicationLaunch(_ context: UnsafeMutableRawPointer?) {
  if let context { Unmanaged<ApplicationLaunchRequest>.fromOpaque(context).release() }
}

/// Resolves the wait once without retaining a cancelled continuation in the AppKit callback.
final class ApplicationLaunchRequest: Sendable {
  private typealias Outcome = ActionExecutionContext.NativeOutcome
  private enum State {
    case ready
    case waiting(CheckedContinuation<Outcome?, Never>)
    case finished
  }

  private let state = Mutex(State.ready)

  func begin(_ continuation: CheckedContinuation<ActionExecutionContext.NativeOutcome?, Never>)
    -> Bool
  {
    let started = state.withLock { state in
      switch state {
      case .ready:
        state = .waiting(continuation)
        return true
      case .finished:
        return false
      case .waiting:
        preconditionFailure("An application launch can only begin once")
      }
    }
    if !started { continuation.resume(returning: nil) }
    return started
  }

  func finish(_ outcome: ActionExecutionContext.NativeOutcome?) {
    let continuation = state.withLock { state -> CheckedContinuation<Outcome?, Never>? in
      defer { state = .finished }
      guard case .waiting(let continuation) = state else { return nil }
      return continuation
    }
    continuation?.resume(returning: outcome)
  }
}
