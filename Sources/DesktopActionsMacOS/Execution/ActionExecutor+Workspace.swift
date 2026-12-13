import DesktopActions
import DesktopApplications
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

  func executeLaunchApplication(_ applicationIdentifierOrPath: String)
    async throws(CancellationError) -> ActionResult
  {
    try checkCancellation()
    if let pathResult = applicationPathResult(for: applicationIdentifierOrPath) {
      switch pathResult {
      case .valid(let appURL):
        return try await openApplication(
          at: appURL, allowsRunningApplicationSubstitution: false,
          failureMessage: "Failed to launch application at path")
      case .missing:
        return notFoundResult("Application path does not exist")
      case .invalid(let message):
        return invalidInputResult(message)
      }
    }

    let preferBundleIdentifier = applicationIdentifierOrPath.contains(".")
    for useBundleIdentifier in [preferBundleIdentifier, !preferBundleIdentifier] {
      let result =
        if useBundleIdentifier {
          try await launchRegisteredApplication(applicationIdentifierOrPath)
        } else {
          try await launchApplication(named: applicationIdentifierOrPath)
        }
      if let result { return result }
    }

    return notFoundResult("Unable to resolve application")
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

  private func applicationPathResult(for path: String) -> ApplicationPathResult? {
    guard pathLooksLikeFilePath(path) else { return nil }

    let expanded = (path as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: expanded)
    guard FileManager.default.fileExists(atPath: url.path) else { return .missing }

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      isDirectory.boolValue,
      url.pathExtension.lowercased() == "app"
    else {
      return .invalid("Application path must point to an .app bundle")
    }
    return .valid(url)
  }

  private func pathLooksLikeFilePath(_ value: String) -> Bool {
    value.hasPrefix("~") || value.hasPrefix("/") || value.contains("/")
  }

  private func launchRegisteredApplication(_ bundleIdentifier: String)
    async throws(CancellationError) -> ActionResult?
  {
    try checkCancellation()
    let result = try await dependencies.workspace.openRegisteredApplication(
      bundleIdentifier: bundleIdentifier)
    try checkCancellation()
    switch result {
    case .requestAccepted: return .success
    case .failed(.installedApplicationNotFound), .failed(.invalidBundleIdentifier): return nil
    case .failed: return openFailedResult("Failed to launch application by bundle identifier")
    }
  }

  private func launchApplication(named name: String)
    async throws(CancellationError) -> ActionResult?
  {
    try checkCancellation()
    let url = await dependencies.workspace.urlForApplication(named: name)
    try checkCancellation()
    guard let url else { return nil }
    return try await openApplication(
      at: url, allowsRunningApplicationSubstitution: true,
      failureMessage: "Failed to launch application by name")
  }

  private func openApplication(
    at url: URL, allowsRunningApplicationSubstitution: Bool, failureMessage: String
  ) async throws(CancellationError) -> ActionResult {
    try checkCancellation()
    let opened = try await dependencies.workspace.openApplication(
      at: url, allowsRunningApplicationSubstitution: allowsRunningApplicationSubstitution)
    try checkCancellation()
    return opened ? .success : openFailedResult(failureMessage)
  }
}

private enum ApplicationPathResult {
  case valid(URL)
  case missing
  case invalid(String)
}
