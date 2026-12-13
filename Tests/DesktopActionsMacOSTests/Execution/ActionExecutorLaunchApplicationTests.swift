import DesktopActions
import DesktopApplications
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorLaunchApplicationTests: XCTestCase {
  func testLaunchApplicationPreservesNonWhitespaceUnicodeFromRust() async throws {
    let name = "\u{200B}Example"
    let workspace = TestWorkspace(launchResult: .requestAccepted)
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))

    let outcome = try await executor.execute(.launchApplication(" \(name) \n"))
    let targets = await workspace.launchTargets
    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(targets, [name])
  }

  func testLaunchApplicationReturnsInvalidInputForEmptyValueWithoutLaunching() async throws {
    let workspace = TestWorkspace()
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))

    let outcome = try await executor.execute(.launchApplication(" "))
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .invalidInput)
    XCTAssertFalse(error.diagnosticMessage.isEmpty)
    let targets = await workspace.launchTargets
    XCTAssertTrue(targets.isEmpty)
  }

  func testLaunchApplicationMapsAndLogsDesktopApplicationsFailures() async throws {
    let cases:
      [(
        ApplicationTargetLaunchError, ActionErrorCode, ActionExecutorConfiguration.LogLevel, String
      )] = [
        (.pathNotFound, .notFound, .error, "Application path does not exist"),
        (.invalidPath, .invalidInput, .warning, "Application path must point to an .app bundle"),
        (.unresolved, .notFound, .error, "Unable to resolve application"),
        (
          .pathOpenFailed(.invalidApplicationBundleURL), .openFailed, .error,
          "Failed to launch application at path"
        ),
        (
          .namedOpenFailed(.requestRejected), .openFailed, .error,
          "Failed to launch application by name"
        ),
        (
          .registeredOpenFailed(.applicationBundleNotFound), .openFailed, .error,
          "Failed to launch application by bundle identifier"
        ),
      ]
    for (failure, code, level, message) in cases {
      let logs = LogRecorder()
      let workspace = TestWorkspace(launchResult: .failed(failure))
      let executor = ActionExecutor(
        configuration: .init(log: { level, message in logs.record(level, message) }),
        dependencies: makeActionExecutorDependencies(workspace: workspace))

      let outcome = try await executor.execute(.launchApplication("Example"))
      guard case .failure(let error) = outcome.finalResult else {
        XCTFail("Expected failure for \(failure), got: \(outcome.finalResult)")
        continue
      }
      XCTAssertEqual(error.code, code, "\(failure)")
      XCTAssertEqual(error.diagnosticMessage, message)
      XCTAssertTrue(logs.contains(level: level, message: message))
    }
  }
}
