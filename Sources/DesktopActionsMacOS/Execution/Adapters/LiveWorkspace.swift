import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
import Foundation

struct LiveWorkspace: WorkspaceControlling {
  typealias ApplicationOpening =
    @MainActor @Sendable (URL, String?, NSWorkspace.OpenConfiguration) async throws -> Void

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

  func urlForApplication(bundleIdentifier: String) async -> URL? {
    await MainActor.run {
      guard !Task.isCancelled else { return nil }
      return ApplicationManager().installedApplicationURL(bundleIdentifier: bundleIdentifier)
    }
  }

  func urlsForApplications(bundleIdentifier: String) async -> [URL] {
    await MainActor.run {
      guard !Task.isCancelled else { return [] }
      return ApplicationManager().installedApplicationURLs(bundleIdentifier: bundleIdentifier)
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
  func openApplication(
    at url: URL, activates: Bool, expectedBundleIdentifier: String?,
    allowsRunningApplicationSubstitution: Bool
  ) async throws {
    try Task.checkCancellation()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = activates
    configuration.allowsRunningApplicationSubstitution = allowsRunningApplicationSubstitution
    try await requestOpening(url, expectedBundleIdentifier, configuration)
  }

  @MainActor
  private static func requestApplicationOpening(
    at url: URL, expectedBundleIdentifier: String?, configuration: NSWorkspace.OpenConfiguration
  ) async throws {
    switch try await ApplicationManager().openApplication(
      at: url, expectedBundleIdentifier: expectedBundleIdentifier, configuration: configuration)
    {
    case .requestAccepted: return
    case .failed(let error): throw error
    }
  }
}
