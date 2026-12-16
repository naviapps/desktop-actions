import DesktopApplications
import DesktopApplicationsMacOS

struct LiveWorkspace: WorkspaceControlling {
  func launchApplication(_ target: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    try await ApplicationManager().launchApplication(target)
  }
}
