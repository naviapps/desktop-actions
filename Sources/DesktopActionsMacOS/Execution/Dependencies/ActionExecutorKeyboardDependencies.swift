import DesktopActions

package protocol KeyEventPosting: Sendable {
  func postKeyStroke(_ stroke: ActionKeyStroke) -> Bool
  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> MacOSKeyEvents.EditingOutcome
  func postSystemKey(_ code: UInt16) -> Bool
}
