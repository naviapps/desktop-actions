import CDesktopActions

package enum MacOSKeyEvents {
  package enum EditingOutcome: Sendable {
    case posted, unavailableLayout, postingFailed
  }

  package static func postKeyStroke(
    _ virtualKey: UInt16, flags: UInt64, checking check: () -> Bool
  ) -> Bool {
    withCheck(check) { context, callback in
      desktop_actions_macos_post_key_stroke(virtualKey, flags, context, callback)
    } == 1
  }

  package static func postSystemKey(_ code: UInt16, checking check: () -> Bool) -> Bool {
    withCheck(check) { context, callback in
      desktop_actions_macos_post_system_key(code, context, callback)
    } == 1
  }

  @MainActor
  package static func postEditingShortcut(
    _ letter: UInt16, shift: Bool, checking check: () -> Bool
  ) -> EditingOutcome {
    let result = withCheck(check) { context, callback in
      desktop_actions_macos_post_editing_shortcut(letter, shift ? 1 : 0, context, callback)
    }
    switch result {
    case 1: return .posted
    case 2: return .unavailableLayout
    default: return .postingFailed
    }
  }

  private static func withCheck(
    _ check: () -> Bool,
    post: (UnsafeRawPointer, @convention(c) (UnsafeRawPointer?, UInt8) -> UInt8) -> UInt8
  ) -> UInt8 {
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else { return 0 }
    return withoutActuallyEscaping(check) { check in
      // Native posting borrows the check synchronously on the calling thread.
      withUnsafePointer(to: check) { pointer in
        post(UnsafeRawPointer(pointer)) { context, _ in
          guard let context else { return 0 }
          let check = context.assumingMemoryBound(to: (() -> Bool).self).pointee
          return check() ? 1 : 0
        }
      }
    }
  }
}
