import CDesktopActions
import Foundation
import Synchronization

/// The Rust mutex protects reducer state; Swift owns only this native lifetime.
package final class ActionExecutionContext: @unchecked Sendable {
  package enum Dispatch {
    case host, native, mainThread, editing, subprocess, applicationLaunch

    fileprivate init?(_ dispatch: DesktopActionsMacosDispatch) {
      switch dispatch {
      case DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED: return nil
      case DESKTOP_ACTIONS_MACOS_DISPATCH_HOST: self = .host
      case DESKTOP_ACTIONS_MACOS_DISPATCH_NATIVE: self = .native
      case DESKTOP_ACTIONS_MACOS_DISPATCH_MAIN_THREAD: self = .mainThread
      case DESKTOP_ACTIONS_MACOS_DISPATCH_EDITING: self = .editing
      case DESKTOP_ACTIONS_MACOS_DISPATCH_SUBPROCESS: self = .subprocess
      case DESKTOP_ACTIONS_MACOS_DISPATCH_APPLICATION_LAUNCH: self = .applicationLaunch
      default: preconditionFailure("Invalid macOS action run dispatch")
      }
    }
  }

  package enum Prerequisite {
    case accessibility
    case syntheticKeyEvents
    case startSystemEvents
    case automation
    case screenRecording

    fileprivate init?(_ prerequisite: DesktopActionsMacosPrerequisite) {
      switch prerequisite {
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE: return nil
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY: self = .accessibility
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_SYNTHETIC_KEY_EVENTS: self = .syntheticKeyEvents
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_START_SYSTEM_EVENTS: self = .startSystemEvents
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_AUTOMATION: self = .automation
      case DESKTOP_ACTIONS_MACOS_PREREQUISITE_SCREEN_RECORDING: self = .screenRecording
      default: preconditionFailure("Invalid macOS action run prerequisite")
      }
    }
  }

  package struct Next {
    package let id: UInt64
    package let dispatch: Dispatch
    package let prerequisites: [Prerequisite]
    package let step: ActionStep?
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
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else {
      throw ActionCodecError.invalidData("Unsupported native DesktopActions ABI.")
    }
    guard
      let value = data.withUnsafeBytes({ bytes in
        desktop_actions_run_create(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, 0, kind)
      })
    else { throw ActionCodecError.invalidData("Native action run could not be created.") }
    owner = value
  }
  deinit { desktop_actions_run_destroy(owner) }
  package func next(includeStep: Bool = false) -> Next? {
    let native = desktop_actions_macos_run_next(owner, includeStep ? 1 : 0)
    guard let dispatch = Dispatch(native.dispatch) else { return nil }
    let (first, second, third) = native.prerequisites
    do {
      let step = try native.step.map {
        try RustActionJSON.decode(ActionStep.Projection.self, from: $0).step
      }
      precondition(
        step != nil || (!includeStep && dispatch != .host), "Missing macOS action run step")
      return .init(
        id: native.id, dispatch: dispatch,
        prerequisites: [first, second, third].compactMap(Prerequisite.init), step: step)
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
    let request = ApplicationLaunchRequest<NativeOutcome>()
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
  Unmanaged<ApplicationLaunchRequest<ActionExecutionContext.NativeOutcome>>
    .fromOpaque(context).takeUnretainedValue()
    .finish((nil, diagnostic))
}

func releaseApplicationLaunch(_ context: UnsafeMutableRawPointer?) {
  if let context {
    Unmanaged<ApplicationLaunchRequest<ActionExecutionContext.NativeOutcome>>
      .fromOpaque(context).release()
  }
}

/// Resolves the wait once without retaining a cancelled continuation in the AppKit callback.
final class ApplicationLaunchRequest<Outcome: Sendable>: Sendable {
  private enum State {
    case ready
    case waiting(CheckedContinuation<Outcome?, Never>)
    case finished
  }

  private let state = Mutex(State.ready)

  func begin(_ continuation: CheckedContinuation<Outcome?, Never>) -> Bool {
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

  func finish(_ outcome: Outcome?) {
    let continuation = state.withLock { state -> CheckedContinuation<Outcome?, Never>? in
      defer { state = .finished }
      guard case .waiting(let continuation) = state else { return nil }
      return continuation
    }
    continuation?.resume(returning: outcome)
  }
}
