import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
import Foundation

struct LiveWorkspace: WorkspaceControlling {
  func open(_ url: URL) async -> Bool {
    await MainActor.run {
      guard !Task.isCancelled else { return false }
      return NSWorkspace.shared.open(url)
    }
  }

  func launchApplication(_ target: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    try await ApplicationManager().launchApplication(target)
  }
}
