import DesktopApplications
import Foundation

package protocol WorkspaceControlling: Sendable {
  func open(_ url: URL) async -> Bool
  func launchApplication(_ target: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError>
}
