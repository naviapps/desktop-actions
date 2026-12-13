import ApplicationServices
import DesktopActions

package protocol KeyEventPosting: Sendable {
  func postKeyStroke(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool
  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> MacOSKeyEvents.EditingOutcome
  func postSystemKey(_ code: UInt16) -> Bool
}
