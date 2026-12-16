import DesktopActions

final class LiveSystemEventsLauncher: SystemEventsLaunching {
  static let shared = LiveSystemEventsLauncher()

  func ensureRunning() async -> Bool {
    await NativeSystemEvents.ensureRunning()
  }
}
