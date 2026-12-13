import DesktopActionsMacOS
import DesktopApplications
import Foundation

actor TestWorkspace: WorkspaceControlling {
  let openURLResult: Bool
  let registeredLaunchResult: ApplicationRequestResult<ApplicationLaunchError>
  let applicationURLForName: URL?
  let openApplicationResult: Bool
  private(set) var lastOpenedURL: URL?
  private(set) var resolvedBundleIdentifiers: [String] = []
  private(set) var resolvedApplicationNames: [String] = []
  private(set) var openedApplicationURL: URL?
  private var openedApplicationAllowsSubstitution: Bool?

  init(
    openURLResult: Bool = true,
    registeredLaunchResult: ApplicationRequestResult<ApplicationLaunchError> = .failed(
      .installedApplicationNotFound),
    applicationURLForName: URL? = nil,
    openApplicationResult: Bool = true
  ) {
    self.openURLResult = openURLResult
    self.registeredLaunchResult = registeredLaunchResult
    self.applicationURLForName = applicationURLForName
    self.openApplicationResult = openApplicationResult
  }

  func open(_ url: URL) async -> Bool {
    lastOpenedURL = url
    return openURLResult
  }

  func openRegisteredApplication(bundleIdentifier: String)
    async -> ApplicationRequestResult<ApplicationLaunchError>
  {
    resolvedBundleIdentifiers.append(bundleIdentifier)
    return registeredLaunchResult
  }

  func urlForApplication(named name: String) async -> URL? {
    resolvedApplicationNames.append(name)
    return applicationURLForName
  }

  func openApplication(
    at url: URL, allowsRunningApplicationSubstitution: Bool
  ) async -> Bool {
    openedApplicationURL = url
    openedApplicationAllowsSubstitution = allowsRunningApplicationSubstitution
    return openApplicationResult
  }

  var applicationLaunchSnapshot:
    (
      openedApplicationURL: URL?,
      openedApplicationAllowsSubstitution: Bool?,
      resolvedBundleIdentifiers: [String],
      resolvedApplicationNames: [String]
    )
  {
    (
      openedApplicationURL,
      openedApplicationAllowsSubstitution,
      resolvedBundleIdentifiers,
      resolvedApplicationNames
    )
  }
}
