import DesktopActions
import Foundation

extension ActionExecutor {
  func executeOpenFolder(_ path: String) async throws(CancellationError) -> ActionResult {
    try checkCancellation()
    let expanded = (path as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: expanded)

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return notFoundResult("Folder does not exist")
    }

    try checkCancellation()
    return try await openWorkspaceURL(url, failureMessage: "Failed to open folder")
  }

  func executeOpenURL(_ urlString: String) async throws(CancellationError) -> ActionResult {
    try checkCancellation()
    guard let url = URL(string: urlString) else {
      return internalErrorResult("The native URL bridge rejected a validated URL")
    }

    return try await openWorkspaceURL(url, failureMessage: "Failed to open URL")
  }

  func executeLaunchApplication(_ target: String)
    async throws(CancellationError) -> ActionResult
  {
    try checkCancellation()
    let result = try await dependencies.workspace.launchApplication(target)
    try checkCancellation()
    switch result {
    case .requestAccepted: return .success
    case .failed(.pathNotFound): return notFoundResult("Application path does not exist")
    case .failed(.invalidPath):
      return invalidInputResult("Application path must point to an .app bundle")
    case .failed(.unresolved): return notFoundResult("Unable to resolve application")
    case .failed(.pathOpenFailed): return openFailedResult("Failed to launch application at path")
    case .failed(.namedOpenFailed): return openFailedResult("Failed to launch application by name")
    case .failed(.registeredOpenFailed):
      return openFailedResult("Failed to launch application by bundle identifier")
    }
  }

  func executeRunShortcut(_ shortcutName: String) async throws(CancellationError) -> ActionResult {
    try checkCancellation()
    var components = URLComponents()
    components.scheme = "shortcuts"
    components.host = "run-shortcut"
    components.queryItems = [
      URLQueryItem(name: "name", value: shortcutName)
    ]

    guard let url = components.url else {
      return internalErrorResult("Failed to build shortcut URL")
    }

    return try await openWorkspaceURL(url, failureMessage: "Failed to run shortcut")
  }

  private func openWorkspaceURL(_ url: URL, failureMessage: String)
    async throws(CancellationError) -> ActionResult
  {
    let opened = await dependencies.workspace.open(url)
    try checkCancellation()
    return opened ? .success : openFailedResult(failureMessage)
  }
}
