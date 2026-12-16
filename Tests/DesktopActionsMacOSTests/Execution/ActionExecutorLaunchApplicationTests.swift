import DesktopActions
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorLaunchApplicationTests: XCTestCase {
  func testLaunchApplicationPreservesNonWhitespaceUnicodeFromRust() async throws {
    let name = "\u{200B}Example"
    let workspace = TestWorkspace(launchResult: .success)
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

  func testNativeLaunchStagesAndLogsResolutionFailures() async throws {
    let directory = try makeTemporaryDirectory()
    let missing = directory.appendingPathComponent("missing.app")
    let invalid = directory.appendingPathComponent("folder")
    let emptyBundle = directory.appendingPathComponent("empty.app")
    try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: emptyBundle, withIntermediateDirectories: false)
    let cases:
      [(
        URL, ActionErrorCode, ActionExecutorConfiguration.LogLevel, String
      )] = [
        (missing, .notFound, .error, "Application path does not exist"),
        (invalid, .invalidInput, .warning, "Application path must point to an .app bundle"),
        (emptyBundle, .openFailed, .error, "Failed to launch application at path"),
      ]
    for (target, code, level, message) in cases {
      let logs = LogRecorder()
      let executor = ActionExecutor(
        configuration: .init(log: { level, message in logs.record(level, message) }),
        dependencies: makeActionExecutorDependencies(workspace: nil))

      let outcome = try await executor.execute(.launchApplication(target.path))
      guard case .failure(let error) = outcome.finalResult else {
        XCTFail("Expected failure for \(target), got: \(outcome.finalResult)")
        continue
      }
      XCTAssertEqual(error.code, code)
      XCTAssertEqual(error.diagnosticMessage, message)
      XCTAssertTrue(logs.contains(level: level, message: message))
      XCTAssertEqual(outcome.attempts.count, 1)
      XCTAssertNotNil(outcome.attempts.first?.duration)
    }
  }
}
