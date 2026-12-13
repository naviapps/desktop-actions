import DesktopActions
import DesktopApplications
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorLaunchApplicationTests: XCTestCase {
  func testLaunchApplicationPreservesNonWhitespaceUnicodeFromRust() async throws {
    let name = "\u{200B}Example"
    let workspace = TestWorkspace(
      applicationURLForName: URL(fileURLWithPath: "/fixture/Example.app"))
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))
    let outcome = try await executor.execute(.launchApplication(" \(name) \n"))
    let snapshot = await workspace.applicationLaunchSnapshot
    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(snapshot.resolvedApplicationNames, [name])
  }

  func testLaunchApplicationReturnsInvalidInputForEmptyValue() async throws {
    let workspace = TestWorkspace()
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication(" "))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .invalidInput)
    XCTAssertFalse(error.diagnosticMessage.isEmpty)
    let snapshot = await workspace.applicationLaunchSnapshot
    XCTAssertNil(snapshot.openedApplicationURL)
    XCTAssertTrue(snapshot.resolvedBundleIdentifiers.isEmpty)
    XCTAssertTrue(snapshot.resolvedApplicationNames.isEmpty)
  }

  func testLaunchApplicationReturnsOpenFailedWhenRegisteredLaunchIsRejected() async throws {
    let logs = LogRecorder()

    let executor = ActionExecutor(
      configuration: .init(log: { level, message in logs.record(level, message) }),
      dependencies: makeActionExecutorDependencies(
        workspace: TestWorkspace(registeredLaunchResult: .failed(.requestRejected))
      )
    )

    let outcome = try await executor.execute(.launchApplication("com.example.app"))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .openFailed)
    XCTAssertTrue(error.diagnosticMessage.contains("bundle identifier"))
    XCTAssertTrue(
      logs.contains(level: .error, message: "Failed to launch application by bundle identifier")
    )
  }

  func testLaunchApplicationReturnsOpenFailedWhenPathLaunchIsRejected() async throws {
    let tempURL = try makeTemporaryApplicationBundleDirectory()
    let logs = LogRecorder()

    let executor = ActionExecutor(
      configuration: .init(log: { level, message in logs.record(level, message) }),
      dependencies: makeActionExecutorDependencies(
        workspace: TestWorkspace(openApplicationResult: false)
      )
    )

    let outcome = try await executor.execute(.launchApplication(tempURL.path))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .openFailed)
    XCTAssertTrue(error.diagnosticMessage.contains("Failed to launch application at path"))
    XCTAssertTrue(logs.contains(level: .error, message: "Failed to launch application at path"))
  }

  func testLaunchApplicationUsesExistingPathBeforeBundleIdentifierLookup() async throws {
    let tempURL = try makeTemporaryApplicationBundleDirectory()
    let workspace = TestWorkspace(registeredLaunchResult: .requestAccepted)
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication(tempURL.path))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(snapshot.openedApplicationURL?.standardized.path, tempURL.standardized.path)
    XCTAssertEqual(snapshot.openedApplicationAllowsSubstitution, false)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, [])
    XCTAssertEqual(snapshot.resolvedApplicationNames, [])
  }

  func testLiveExplicitPathLaunchDoesNotSubstituteAnotherRunningCopy() async throws {
    let bundle = try makeTemporaryApplicationBundleDirectory()
    let opened = InvocationRecorder()
    let workspace = LiveWorkspace(requestOpening: { url, configuration in
      XCTAssertEqual(url.standardizedFileURL, bundle.standardizedFileURL)
      XCTAssertTrue(configuration.activates)
      XCTAssertFalse(configuration.allowsRunningApplicationSubstitution)
      XCTAssertFalse(configuration.createsNewApplicationInstance)
      opened.record()
      return true
    })
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))

    let outcome = try await executor.execute(.launchApplication(bundle.path))

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(opened.invocationCount, 1)
  }

  func testLaunchApplicationExpandsTildeApplicationPath() async throws {
    let appName = ".desktop-actions-\(UUID().uuidString).app"
    let appURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(appName)
    try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: appURL)
    }
    let workspace = TestWorkspace(registeredLaunchResult: .requestAccepted)
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication("~/\(appName)"))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(snapshot.openedApplicationURL?.standardized.path, appURL.standardized.path)
    XCTAssertEqual(snapshot.openedApplicationAllowsSubstitution, false)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, [])
    XCTAssertEqual(snapshot.resolvedApplicationNames, [])
  }

  func testLaunchApplicationRejectsExistingNonApplicationPath() async throws {
    let tempURL = try makeTemporaryDirectory()
    let workspace = TestWorkspace(registeredLaunchResult: .requestAccepted)
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication(tempURL.path))
    let snapshot = await workspace.applicationLaunchSnapshot

    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .invalidInput)
    XCTAssertTrue(error.diagnosticMessage.contains(".app bundle"))
    XCTAssertNil(snapshot.openedApplicationURL)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, [])
    XCTAssertEqual(snapshot.resolvedApplicationNames, [])
  }

  func testLaunchApplicationReturnsNotFoundForMissingApplicationPath() async throws {
    let missingURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("app")
    let workspace = TestWorkspace(
      registeredLaunchResult: .requestAccepted,
      applicationURLForName: URL(fileURLWithPath: "/Applications/Other.app")
    )
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication(missingURL.path))
    let snapshot = await workspace.applicationLaunchSnapshot

    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .notFound)
    XCTAssertTrue(error.diagnosticMessage.contains("Application path does not exist"))
    XCTAssertNil(snapshot.openedApplicationURL)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, [])
    XCTAssertEqual(snapshot.resolvedApplicationNames, [])
  }

  func testLaunchApplicationResolvesApplicationNameBeforeBundleIdentifierLookup() async throws {
    let tempURL = try makeTemporaryDirectory()
    let workspace = TestWorkspace(
      applicationURLForName: tempURL
    )
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication("Safari"))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(snapshot.openedApplicationURL?.standardized.path, tempURL.standardized.path)
    XCTAssertEqual(snapshot.openedApplicationAllowsSubstitution, true)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, [])
    XCTAssertEqual(snapshot.resolvedApplicationNames, ["Safari"])
  }

  func testLaunchApplicationFallsBackToBundleIdentifierWhenNameLookupMisses() async throws {
    let workspace = TestWorkspace(registeredLaunchResult: .requestAccepted)
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication("Safari"))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertNil(snapshot.openedApplicationURL)
    XCTAssertEqual(snapshot.resolvedApplicationNames, ["Safari"])
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, ["Safari"])
  }

  func testLaunchApplicationResolvesBundleIdentifierBeforeApplicationName() async throws {
    let workspace = TestWorkspace(
      registeredLaunchResult: .requestAccepted,
      applicationURLForName: URL(fileURLWithPath: "/Applications/Other.app")
    )
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication("com.example.app"))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertNil(snapshot.openedApplicationURL)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, ["com.example.app"])
    XCTAssertEqual(snapshot.resolvedApplicationNames, [])
  }

  func testLaunchApplicationDoesNotTryNameWhenAllRegisteredCopiesAreStale() async throws {
    let workspace = TestWorkspace(
      registeredLaunchResult: .failed(.applicationBundleNotFound),
      applicationURLForName: URL(fileURLWithPath: "/fixture/Unrelated.app"))
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))

    let outcome = try await executor.execute(.launchApplication("com.example.app"))

    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure")
    }
    let snapshot = await workspace.applicationLaunchSnapshot
    XCTAssertEqual(error.code, .openFailed)
    XCTAssertTrue(snapshot.resolvedApplicationNames.isEmpty)
  }

  func testLaunchApplicationFallsBackToApplicationNameWhenBundleIdentifierLookupMisses()
    async throws
  {
    let tempURL = try makeTemporaryDirectory()
    let workspace = TestWorkspace(
      applicationURLForName: tempURL
    )
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies(workspace: workspace)
    )

    let outcome = try await executor.execute(.launchApplication("Preview.app"))
    let snapshot = await workspace.applicationLaunchSnapshot

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(snapshot.openedApplicationURL?.standardized.path, tempURL.standardized.path)
    XCTAssertEqual(snapshot.resolvedBundleIdentifiers, ["Preview.app"])
    XCTAssertEqual(snapshot.resolvedApplicationNames, ["Preview.app"])
  }

  func testLaunchApplicationReturnsNotFoundWhenNoCandidateFound() async throws {
    let executor = ActionExecutor(
      configuration: .init(),
      dependencies: makeActionExecutorDependencies()
    )

    let outcome = try await executor.execute(.launchApplication("com.example.missing"))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .notFound)
    XCTAssertTrue(error.diagnosticMessage.contains("Unable to resolve application"))
  }

  func testLaunchApplicationReturnsOpenFailedWhenNameLaunchIsRejected() async throws {
    let tempURL = try makeTemporaryDirectory()
    let logs = LogRecorder()

    let executor = ActionExecutor(
      configuration: .init(log: { level, message in logs.record(level, message) }),
      dependencies: makeActionExecutorDependencies(
        workspace: TestWorkspace(
          applicationURLForName: tempURL,
          openApplicationResult: false
        )
      )
    )

    let outcome = try await executor.execute(.launchApplication("Safari"))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .openFailed)
    XCTAssertTrue(error.diagnosticMessage.contains("Failed to launch application by name"))
    XCTAssertTrue(logs.contains(level: .error, message: "Failed to launch application by name"))
  }
}
