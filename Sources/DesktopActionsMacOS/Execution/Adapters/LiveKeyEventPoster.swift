import DesktopActions

struct LiveKeyEventPoster: KeyEventPosting {
  func postKeyStroke(_ stroke: ActionKeyStroke) -> Bool {
    MacOSKeyEvents.postKeyStroke(stroke) { !Task.isCancelled }
  }

  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> MacOSKeyEvents.EditingOutcome {
    MacOSKeyEvents.postEditingShortcut(letter, shift: shift) { !Task.isCancelled }
  }

  func postSystemKey(_ code: UInt16) -> Bool {
    MacOSKeyEvents.postSystemKey(code) { !Task.isCancelled }
  }
}
