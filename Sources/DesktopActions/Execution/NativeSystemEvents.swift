import CDesktopActions

@MainActor
package enum NativeSystemEvents {
  package static func isRunning() -> Bool {
    desktop_actions_macos_system_events_is_running() == 1
  }

  package static func launch() async {
    guard !Task.isCancelled else { return }
    let request = ApplicationLaunchRequest<Void>()
    _ = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard request.begin(continuation) else { return }
        let context = Unmanaged.passRetained(request).toOpaque()
        let status = desktop_actions_macos_begin_system_events_launch(
          context, { _ in Task.isCancelled ? 0 : 1 }, completeSystemEventsLaunch,
          releaseSystemEventsLaunch)
        if status != 0 { request.finish(nil) }
      }
    } onCancel: {
      request.finish(nil)
    }
  }
}

private func completeSystemEventsLaunch(_ context: UnsafeMutableRawPointer?) {
  if let context {
    Unmanaged<ApplicationLaunchRequest<Void>>.fromOpaque(context).takeUnretainedValue().finish(())
  }
}

private func releaseSystemEventsLaunch(_ context: UnsafeMutableRawPointer?) {
  if let context { Unmanaged<ApplicationLaunchRequest<Void>>.fromOpaque(context).release() }
}
