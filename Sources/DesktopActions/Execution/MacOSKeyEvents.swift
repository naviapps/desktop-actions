import CDesktopActions

package enum MacOSKeyEvents {
  package static func postKeyStroke(
    _ virtualKey: UInt16, flags: UInt64, checking check: (Bool) -> Bool
  ) -> Bool {
    withCheck(check) { context, callback in
      desktop_actions_macos_post_key_stroke(virtualKey, flags, context, callback)
    }
  }

  package static func postSystemKey(_ code: UInt16, checking check: (Bool) -> Bool) -> Bool {
    withCheck(check) { context, callback in
      desktop_actions_macos_post_system_key(code, context, callback)
    }
  }

  private static func withCheck(
    _ check: (Bool) -> Bool,
    post: (UnsafeRawPointer, @convention(c) (UnsafeRawPointer?, UInt8) -> UInt8) -> UInt8
  ) -> Bool {
    guard desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION else { return false }
    return withoutActuallyEscaping(check) { check in
      // Native posting borrows the check synchronously on the calling thread.
      withUnsafePointer(to: check) { pointer in
        post(UnsafeRawPointer(pointer)) { context, recheckLayout in
          guard let context else { return 0 }
          let check = context.assumingMemoryBound(to: ((Bool) -> Bool).self).pointee
          return check(recheckLayout != 0) ? 1 : 0
        } == 1
      }
    }
  }
}
