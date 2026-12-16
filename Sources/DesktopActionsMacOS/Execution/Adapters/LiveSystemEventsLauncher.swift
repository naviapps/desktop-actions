import DesktopActions

final class LiveSystemEventsLauncher: SystemEventsLaunching {
  static let shared = LiveSystemEventsLauncher()

  private let coordinator: SystemEventsLaunchCoordinator

  init(
    isRunning: @escaping @Sendable () async -> Bool = {
      await MainActor.run { NativeSystemEvents.isRunning() }
    },
    launch: @escaping @Sendable () async -> Void = {
      await NativeSystemEvents.launch()
    },
    sleep: @escaping @Sendable (UInt64) async -> Void = { nanoseconds in
      try? await Task.sleep(nanoseconds: nanoseconds)
    }
  ) {
    coordinator = SystemEventsLaunchCoordinator(
      isRunning: isRunning,
      launch: launch,
      sleep: sleep
    )
  }

  func ensureRunning() async -> Bool {
    await coordinator.ensureRunning()
  }
}
