import DesktopActionsMacOS
import DesktopApplications
import Foundation

actor TestWorkspace: WorkspaceControlling {
  let openURLResult: Bool
  let launchResult: ApplicationRequestResult<ApplicationTargetLaunchError>
  private(set) var lastOpenedURL: URL?
  private(set) var launchTargets: [String] = []

  init(
    openURLResult: Bool = true,
    launchResult: ApplicationRequestResult<ApplicationTargetLaunchError> = .failed(.unresolved)
  ) {
    self.openURLResult = openURLResult
    self.launchResult = launchResult
  }

  func open(_ url: URL) async -> Bool {
    lastOpenedURL = url
    return openURLResult
  }

  func launchApplication(_ target: String)
    async -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    launchTargets.append(target)
    return launchResult
  }
}
