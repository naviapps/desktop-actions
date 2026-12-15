import DesktopActions

package protocol FocusedWindowControlling: Sendable {
  @MainActor
  func perform(_ execution: WindowingExecution) -> ActionResult
}
