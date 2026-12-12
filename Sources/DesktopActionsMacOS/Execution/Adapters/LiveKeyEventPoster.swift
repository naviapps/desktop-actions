import ApplicationServices

struct LiveKeyEventPoster: KeyEventPosting {
  private let keyStrokePoster: KeyStrokeEventPoster
  private static let modifierFlags: CGEventFlags = [
    .maskAlphaShift, .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskHelp,
    .maskSecondaryFn,
  ]

  init() {
    keyStrokePoster = KeyStrokeEventPoster(
      currentModifierFlags: {
        CGEventSource.flagsState(.hidSystemState).intersection(Self.modifierFlags)
      },
      postKeyEvent: { $0.post(tap: .cghidEventTap) })
  }

  func postKeyStroke(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool {
    keyStrokePoster.postKeyStroke(virtualKey: virtualKey, flags: flags)
  }

  @MainActor
  func postKeyStroke(
    virtualKey: CGKeyCode, flags: CGEventFlags, beforePosting: @MainActor () -> Bool
  ) -> Bool {
    keyStrokePoster.postKeyStroke(
      virtualKey: virtualKey, flags: flags, beforePosting: beforePosting)
  }

  func postSystemKey(_ code: UInt16) -> Bool {
    SystemKeyEventPoster { $0.post(tap: .cghidEventTap) }.post(code)
  }
}
