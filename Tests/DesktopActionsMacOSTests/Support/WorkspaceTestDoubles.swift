import DesktopActionsMacOS
import DesktopApplications

actor TestWorkspace: WorkspaceControlling {
  let launchResult: ApplicationRequestResult<ApplicationTargetLaunchError>
  private(set) var launchTargets: [String] = []

  init(
    launchResult: ApplicationRequestResult<ApplicationTargetLaunchError> = .failed(.unresolved)
  ) {
    self.launchResult = launchResult
  }

  func launchApplication(_ target: String)
    async -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    launchTargets.append(target)
    return launchResult
  }
}
