import DesktopActions

package protocol KeyEventPosting: Sendable {
  func postKeyStroke(_ stroke: ActionKeyStroke) -> ActionResult
  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> ActionResult
  func postSystemKey(_ code: UInt16) -> ActionResult
}
