import ApplicationServices
import DesktopActions

struct LiveKeyEventPoster: KeyEventPosting {
  func postKeyStroke(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool {
    MacOSKeyEvents.postKeyStroke(virtualKey, flags: flags.rawValue) { _ in !Task.isCancelled }
  }

  @MainActor
  func postKeyStroke(
    virtualKey: CGKeyCode, flags: CGEventFlags, beforePosting: @MainActor () -> Bool
  ) -> Bool {
    MacOSKeyEvents.postKeyStroke(virtualKey, flags: flags.rawValue) { recheckLayout in
      !Task.isCancelled && (!recheckLayout || MainActor.assumeIsolated { beforePosting() })
    }
  }

  func postSystemKey(_ code: UInt16) -> Bool {
    MacOSKeyEvents.postSystemKey(code) { _ in !Task.isCancelled }
  }
}
