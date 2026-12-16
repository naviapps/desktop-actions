import DesktopActions
import DesktopActionsMacOS
import XCTest

final class ActionExecutorWorkspaceTests: XCTestCase {
  func testInvalidWorkspaceInputsFailBeforeNativeDispatch() async throws {
    let executor = ActionExecutor()
    for (action, message) in [
      (ActionRequest.openURL(" "), "String input must not be empty."),
      (.openURL("example.com/path"), "Invalid absolute URL"),
      (.openURL("https:example"), "Invalid absolute URL"),
      (.openFolder("   "), "String input must not be empty."),
      (.runShortcut(" "), "String input must not be empty."),
    ] {
      let report = try await executor.execute(action)
      XCTAssertEqual(report.finalResult, .failure(.invalidInput(message)))
      XCTAssertEqual(report.attempts.count, 1)
    }
  }

  func testMissingFolderAndFilePathsRecordAndLogNativeFailure() async throws {
    let missing = try makeTemporaryDirectory().appendingPathComponent("missing")
    let file = try makeTemporaryFile()
    for path in [missing.path, file.path] {
      let logs = LogRecorder()
      let executor = ActionExecutor(
        configuration: .init(log: { level, message in logs.record(level, message) }))

      let report = try await executor.execute(.openFolder(path))

      XCTAssertEqual(report.finalResult, .failure(.notFound("Folder does not exist")))
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertEqual(report.attempts.first?.result, report.finalResult)
      XCTAssertEqual(report.attempts.first?.requiredPermissions, [])
      XCTAssertNotNil(report.attempts.first?.duration)
      XCTAssertTrue(logs.contains(level: .error, message: "Folder does not exist"))
    }
  }
}
