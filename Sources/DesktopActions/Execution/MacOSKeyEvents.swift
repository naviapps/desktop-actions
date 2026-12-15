import CDesktopActions

package enum MacOSKeyEvents {
  package enum EditingOutcome: Sendable {
    case posted, unavailableLayout, postingFailed
  }

  package static func postKeyStroke(
    _ stroke: ActionKeyStroke, checking check: () -> Bool
  ) -> Bool {
    post(
      UInt32(DESKTOP_ACTIONS_MACOS_KEY_PHYSICAL), key: stroke.virtualKeyCode,
      modifiers: stroke.modifiers.rawValue, checking: check) == 1
  }

  package static func postSystemKey(_ code: UInt16, checking check: () -> Bool) -> Bool {
    post(UInt32(DESKTOP_ACTIONS_MACOS_KEY_SYSTEM), key: code, checking: check) == 1
  }

  @MainActor
  package static func postEditingShortcut(
    _ letter: UInt16, shift: Bool, checking check: () -> Bool
  ) -> EditingOutcome {
    let result = post(
      UInt32(DESKTOP_ACTIONS_MACOS_KEY_EDITING), key: letter,
      modifiers: shift ? ActionModifiers.shift.rawValue : 0, checking: check)
    switch result {
    case 1: return .posted
    case 2: return .unavailableLayout
    default: return .postingFailed
    }
  }

  private static func post(
    _ kind: UInt32, key: UInt16, modifiers: UInt16 = 0, checking check: () -> Bool
  ) -> UInt8 {
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else { return 0 }
    return withoutActuallyEscaping(check) { check in
      // Native posting borrows the check synchronously on the calling thread.
      withUnsafePointer(to: check) { pointer in
        desktop_actions_macos_post_key_pair(kind, key, modifiers, UnsafeRawPointer(pointer)) {
          context in
          guard let context else { return 0 }
          let check = context.assumingMemoryBound(to: (() -> Bool).self).pointee
          return check() ? 1 : 0
        }
      }
    }
  }
}
