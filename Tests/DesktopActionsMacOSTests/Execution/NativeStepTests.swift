import DesktopActions
import XCTest

@testable import DesktopActionsMacOS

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

  @MainActor
  func testCancelledWorkspaceDispatchLeavesStepOutstanding() async throws {
    let missing = try makeTemporaryDirectory().appendingPathComponent("missing")
    let context = ActionExecutionContext(action: .openFolder(missing.path))
    let id = try XCTUnwrap(context.next()).id
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return try ActionExecutor.performMainThreadStep(context: context, id: id)
    }
    do {
      _ = try await task.value
      XCTFail("Cancelled workspace dispatch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }

    let outcome = try ActionExecutor.performMainThreadStep(context: context, id: id)
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.diagnostic?.message, "Folder does not exist")
    guard outcome.result == nil else { return }
    context.record(outcome.result, id: id, duration: .seconds(1))
    XCTAssertNil(context.next())
    XCTAssertEqual(
      context.report().outcome.finalResult, .failure(.notFound("Folder does not exist")))
  }

  @MainActor
  func testCancelledFrontmostDispatchStagesFailureWithoutControllingAnApplication() async throws {
    let cases: [(ActionMethod, String)] = [
      (.hideFrontmostApplication, "Failed to hide frontmost application"),
      (.terminateFrontmostApplication, "Failed to terminate frontmost application"),
    ]
    for (method, message) in cases {
      let context = ActionExecutionContext(plan: .init(steps: [.init(method: method)]))
      let id = try XCTUnwrap(context.next()).id
      let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return context.performNativeStep(id: id)
      }
      let outcome = await task.value
      XCTAssertNil(outcome.result)
      XCTAssertEqual(outcome.diagnostic?.isWarning, false)
      XCTAssertEqual(outcome.diagnostic?.message, message)
      context.record(outcome.result, id: id, duration: .seconds(1))
      XCTAssertNil(context.next())
      XCTAssertEqual(context.report().outcome.finalResult, .failure(.internalError(message)))
    }
  }

  @MainActor
  func testCancelledApplicationLaunchCanBeRetriedWithoutAStagedOutcome() async throws {
    let missing = try makeTemporaryDirectory().appendingPathComponent("missing.app")
    let context = ActionExecutionContext(action: .launchApplication(missing.path))
    let id = try XCTUnwrap(context.next()).id
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return try await context.performApplicationLaunch(id: id)
    }
    do {
      _ = try await task.value
      XCTFail("Cancelled launch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }

    let outcome = try await context.performApplicationLaunch(id: id)
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.diagnostic?.message, "Application path does not exist")
    context.record(outcome.result, id: id, duration: .seconds(1))
    XCTAssertNil(context.next())
    XCTAssertEqual(
      context.report().outcome.finalResult, .failure(.notFound("Application path does not exist")))
  }
}
