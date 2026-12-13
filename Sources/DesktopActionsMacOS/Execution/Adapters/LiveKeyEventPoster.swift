import ApplicationServices
import DesktopActions

struct LiveKeyEventPoster: KeyEventPosting {
  func postKeyStroke(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool {
    MacOSKeyEvents.postKeyStroke(virtualKey, flags: flags.rawValue) { !Task.isCancelled }
  }

  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> MacOSKeyEvents.EditingOutcome {
    MacOSKeyEvents.postEditingShortcut(letter, shift: shift) { !Task.isCancelled }
  }

  func postSystemKey(_ code: UInt16) -> Bool {
    MacOSKeyEvents.postSystemKey(code) { !Task.isCancelled }
  }
}
