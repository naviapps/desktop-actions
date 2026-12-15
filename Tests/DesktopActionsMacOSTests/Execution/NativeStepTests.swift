import DesktopActions
import XCTest

final class NativeStepTests: XCTestCase {
  @MainActor
  func testCancelledEditingStagesFailureWithoutPosting() async throws {
    let context = ActionExecutionContext(action: .undo)
    let id = try XCTUnwrap(context.next()).id
    let error = ActionError.internalError("Failed to post key stroke event")
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return context.performNativeStep(id: id)
    }
    let outcome = await task.value
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.diagnostic?.isWarning, false)
    XCTAssertEqual(outcome.diagnostic?.message, error.diagnosticMessage)

    guard outcome.result == nil else { return }
    context.record(outcome.result, id: id, duration: .seconds(1))
    XCTAssertNil(context.next())
    let report = context.report().outcome
    XCTAssertEqual(report.finalResult, .failure(error))
    XCTAssertEqual(report.attempts.first?.duration, .seconds(1))
  }
}
