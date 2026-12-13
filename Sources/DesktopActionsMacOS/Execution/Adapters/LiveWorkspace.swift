import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
import Foundation

struct LiveWorkspace: WorkspaceControlling {
  typealias ApplicationOpening =
    @MainActor @Sendable (URL, NSWorkspace.OpenConfiguration) async throws(CancellationError)
    -> Bool

  private let applicationSearchDirectories: [String]
  private let requestOpening: ApplicationOpening

  init(
    applicationSearchDirectories: [String] = ApplicationManager.defaultSearchDirectories,
    requestOpening: @escaping ApplicationOpening = Self.requestApplicationOpening
  ) {
    self.applicationSearchDirectories = applicationSearchDirectories
    self.requestOpening = requestOpening
  }

  func open(_ url: URL) async -> Bool {
    await MainActor.run {
      guard !Task.isCancelled else { return false }
      return NSWorkspace.shared.open(url)
    }
  }

  func urlForApplication(named name: String) async -> URL? {
    await MainActor.run {
      guard !Task.isCancelled else { return nil }
      return ApplicationManager().installedApplicationURL(
        named: name, searchDirectories: applicationSearchDirectories)
    }
  }

  @MainActor
  func openRegisteredApplication(bundleIdentifier: String)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError>
  {
    try await ApplicationManager().openRegisteredApplication(
      bundleIdentifier: bundleIdentifier,
      configuration: Self.openingConfiguration(allowsRunningApplicationSubstitution: true))
  }

  @MainActor
  func openApplication(
    at url: URL, allowsRunningApplicationSubstitution: Bool
  ) async throws(CancellationError) -> Bool {
    if Task.isCancelled { throw CancellationError() }
    return try await requestOpening(
      url,
      Self.openingConfiguration(
        allowsRunningApplicationSubstitution: allowsRunningApplicationSubstitution))
  }

  @MainActor
  private static func openingConfiguration(allowsRunningApplicationSubstitution: Bool)
    -> NSWorkspace.OpenConfiguration
  {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.allowsRunningApplicationSubstitution = allowsRunningApplicationSubstitution
    return configuration
  }

  @MainActor
  private static func requestApplicationOpening(
    at url: URL, configuration: NSWorkspace.OpenConfiguration
  ) async throws(CancellationError) -> Bool {
    try await ApplicationManager().openApplication(at: url, configuration: configuration)
      == .requestAccepted
  }
}
