import DesktopActions

package protocol WorkspaceControlling: Sendable {
  func launchApplication(_ target: String) async throws(CancellationError) -> ActionResult
}
