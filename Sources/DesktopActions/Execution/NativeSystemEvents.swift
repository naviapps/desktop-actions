import CDesktopActions
import Synchronization

@MainActor
package enum NativeSystemEvents {
  package static func ensureRunning() async -> Bool {
    await waitForReadiness(
      begin: desktop_actions_macos_begin_system_events_readiness,
      cancel: { desktop_actions_macos_cancel_system_events_readiness($0) }
    )
  }

  static func waitForReadiness(
    begin: (
      UnsafeMutableRawPointer?,
      @Sendable @convention(c) (UnsafeMutableRawPointer?, UInt8) -> Void,
      @Sendable @convention(c) (UnsafeMutableRawPointer?) -> Void
    ) -> UInt64,
    cancel: @escaping @Sendable (UInt64) -> Void
  ) async -> Bool {
    let registration = Mutex(Registration.starting)
    let running = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else {
          continuation.resume(returning: false)
          return
        }
        let context = Unmanaged.passRetained(ReadinessContinuation(continuation)).toOpaque()
        let waiter = begin(context, completeSystemEventsReadiness, releaseSystemEventsReadiness)
        guard waiter != 0 else {
          continuation.resume(returning: false)
          return
        }
        let cancelled = registration.withLock { state in
          guard case .starting = state else { return true }
          state = .registered(waiter)
          return false
        }
        if cancelled { cancel(waiter) }
      }
    } onCancel: {
      let waiter = registration.withLock { state -> UInt64? in
        defer { state = .cancelled }
        guard case .registered(let waiter) = state else { return nil }
        return waiter
      }
      if let waiter { cancel(waiter) }
    }
    return running && !Task.isCancelled
  }

  private enum Registration {
    case starting
    case registered(UInt64)
    case cancelled
  }
}

private final class ReadinessContinuation: Sendable {
  let continuation: CheckedContinuation<Bool, Never>

  init(_ continuation: CheckedContinuation<Bool, Never>) {
    self.continuation = continuation
  }
}

private func completeSystemEventsReadiness(_ context: UnsafeMutableRawPointer?, _ running: UInt8) {
  guard let context else { return }
  Unmanaged<ReadinessContinuation>.fromOpaque(context).takeUnretainedValue()
    .continuation.resume(returning: running == 1)
}

private func releaseSystemEventsReadiness(_ context: UnsafeMutableRawPointer?) {
  if let context { Unmanaged<ReadinessContinuation>.fromOpaque(context).release() }
}
