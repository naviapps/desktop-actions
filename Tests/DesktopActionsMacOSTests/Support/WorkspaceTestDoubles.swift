import DesktopActions
import DesktopActionsMacOS

actor TestWorkspace: WorkspaceControlling {
  let launchResult: ActionResult
  private(set) var launchTargets: [String] = []

  init(
    launchResult: ActionResult = .failure(.notFound("Unable to resolve application"))
  ) {
    self.launchResult = launchResult
  }

  func launchApplication(_ target: String)
    async -> ActionResult
  {
    launchTargets.append(target)
    return launchResult
  }
}
