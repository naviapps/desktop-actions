import DesktopApplications
import Foundation

package protocol WorkspaceControlling: Sendable {
  func open(_ url: URL) async -> Bool
  func urlForApplication(named name: String) async -> URL?
  func openRegisteredApplication(bundleIdentifier: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError>
  func openApplication(
    at url: URL, allowsRunningApplicationSubstitution: Bool
  ) async throws(CancellationError) -> Bool
}
