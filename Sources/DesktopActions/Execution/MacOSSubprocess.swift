import CDesktopActions
import Dispatch
import Foundation

package enum MacOSSubprocess {
  package enum Capture: String, Encodable, Sendable {
    case none, shortcuts
  }

  package enum Failure: Error {
    case timedOut, outputLimitExceeded, executionFailed, unavailable, invalidOutput
  }

  package struct Completion: Sendable {
    package enum Termination: Sendable {
      case exited(Int32)
      case signaled(Int32)
    }

    package let termination: Termination
    package let shortcutNames: [String]?

    package var succeeded: Bool {
      if case .exited(0) = termination { return true }
      return false
    }
  }

  package static func run(
    executable: URL, arguments: [String], capture: Capture = .none,
    maximumOutputBytes: UInt64 = 0, timeout: Duration? = nil
  ) async throws -> Completion {
    try Task.checkCancellation()
    guard executable.isFileURL,
      desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION
    else { throw Failure.executionFailed }
    let request = Request(
      executable: executable.path, arguments: arguments, capture: capture,
      maximumOutputBytes: maximumOutputBytes, timeoutNanoseconds: timeout.map(nanoseconds))
    let reply: Reply? = try await runOnWorker { control in
      guard let control else { return nil }
      return try? RustActionJSON.decode(Reply.self, from: JSONEncoder().encode(request)) {
        bytes, count in
        desktop_actions_macos_subprocess_run(control, bytes, count)
      }
    }
    guard let reply else { throw Failure.executionFailed }
    switch reply.status {
    case .exited, .signaled:
      guard let status = reply.terminationStatus else { throw Failure.executionFailed }
      let termination: Completion.Termination =
        reply.status == .exited ? .exited(status) : .signaled(status)
      return Completion(termination: termination, shortcutNames: reply.shortcutNames)
    case .cancelled: throw CancellationError()
    case .timedOut: throw Failure.timedOut
    case .outputLimitExceeded: throw Failure.outputLimitExceeded
    case .executionFailed: throw Failure.executionFailed
    case .unavailable: throw Failure.unavailable
    case .invalidOutput: throw Failure.invalidOutput
    }
  }

  static func runOnWorker<Value: Sendable>(
    _ operation: @escaping @Sendable (OpaquePointer?) -> Value
  ) async throws(CancellationError) -> Value {
    if Task.isCancelled { throw CancellationError() }
    let control = desktop_actions_macos_subprocess_create().map(Control.init)
    let value = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // Rust returns only after the owned child has been reaped.
        DispatchQueue.global().async {
          continuation.resume(returning: operation(control?.pointer))
        }
      }
    } onCancel: {
      control?.cancel()
    }
    if Task.isCancelled { throw CancellationError() }
    return value
  }

  private struct Request: Encodable, Sendable {
    let executable: String
    let arguments: [String]
    let capture: Capture
    let maximumOutputBytes: UInt64
    let timeoutNanoseconds: UInt64?
  }

  private struct Reply: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
      case exited, signaled, cancelled, unavailable
      case timedOut = "timed-out"
      case outputLimitExceeded = "output-limit-exceeded"
      case executionFailed = "execution-failed"
      case invalidOutput = "invalid-output"
    }

    let status: Status
    let terminationStatus: Int32?
    let shortcutNames: [String]?
  }

  // The Rust handle supports concurrent cancellation and one run. Both closures retain it.
  private final class Control: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { desktop_actions_macos_subprocess_destroy(pointer) }

    func cancel() { desktop_actions_macos_subprocess_cancel(pointer) }

  }

  private static func nanoseconds(_ duration: Duration) -> UInt64 {
    guard duration > .zero else { return 0 }
    let (seconds, attoseconds) = duration.components
    let (whole, secondsOverflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
    let fractional = (UInt64(attoseconds) + 999_999_999) / 1_000_000_000
    let (total, totalOverflow) = whole.addingReportingOverflow(fractional)
    return secondsOverflow || totalOverflow ? .max : total
  }
}
