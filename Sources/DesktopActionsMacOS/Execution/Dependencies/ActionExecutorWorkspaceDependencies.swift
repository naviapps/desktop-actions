import DesktopApplications

package protocol WorkspaceControlling: Sendable {
  func launchApplication(_ target: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError>
}
