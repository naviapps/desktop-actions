import DesktopActions
import WindowManagement
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorWindowingTests: XCTestCase {
  // A macOS display ID is 32-bit. The Rust adapter rejects this target before capturing a window.
  private static let action = ActionRequest.windowPlacement(
    .init(placement: .fill, display: .displayIdentifier(.max)))
  private static let missingDisplay = "Window screen not found: displayIdentifier(\(UInt64.max))"

  func testWindowPlacementRequiresAccessibilityBeforeNativeDispatch() async throws {
    let requests = InvocationRecorder()
    let logs = LogRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { context in
          XCTAssertEqual(context, .accessibility)
          requests.record()
          return false
        }),
        log: logs.record))

    let report = try await executor.execute(Self.action)

    XCTAssertEqual(requests.invocationCount, 1)
    XCTAssertEqual(report.finalResult, .failure(.permissionDenied(.accessibility)))
    XCTAssertEqual(report.attempts.map(\.result), [report.finalResult])
    XCTAssertTrue(logs.contains(level: .warning, message: "Permission denied: accessibility"))
  }

  func testWindowPlacementReportsMissingScreenFromNativeDispatch() async throws {
    let logs = LogRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in true }), log: logs.record))

    let report = try await executor.execute(Self.action)

    XCTAssertEqual(report.finalResult, .failure(.notFound(Self.missingDisplay)))
    XCTAssertEqual(report.attempts.map(\.result), [report.finalResult])
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(report.attempts.first?.durationSeconds), 0)
    XCTAssertTrue(logs.contains(level: .error, message: Self.missingDisplay))
  }

  func testNativeWindowFailureLogsAndRunsAnExplicitFallback() async throws {
    let keys = TestKeyEventPoster()
    let logs = LogRecorder()
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in true }), log: logs.record),
      dependencies: makeActionExecutorDependencies(keyEventPoster: keys))

    let report = try await executor.execute(plan: Self.planWithFallback)

    XCTAssertEqual(report.finalResult, .success)
    XCTAssertEqual(
      report.attempts.map(\.result), [.failure(.notFound(Self.missingDisplay)), .success])
    XCTAssertTrue(logs.contains(level: .error, message: Self.missingDisplay))
    XCTAssertEqual(keys.postedEvents.count, 1)
  }

  func testCancellationAfterWindowPermissionCheckSkipsLoggingAndFallback() async {
    let requests = InvocationRecorder()
    let keys = TestKeyEventPoster()
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in
          requests.record()
          return true
        }),
        log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(keyEventPoster: keys))
    let plan = Self.planWithFallback
    let beforeStep: @Sendable () async -> Bool = {
      if requests.invocationCount > 0 { withUnsafeCurrentTask { $0?.cancel() } }
      return true
    }
    let task = Task { @Sendable in
      try await executor.execute(plan: plan, beforeStep: beforeStep)
    }

    do {
      _ = try await task.value
      XCTFail("Cancellation after permission preparation must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(requests.invocationCount, 1)
    XCTAssertEqual(logs.invocationCount, 0)
    XCTAssertTrue(keys.postedEvents.isEmpty)
  }

  @MainActor
  func testCancellationWhileQueuedToMainActorLeavesWindowStepOutstanding() async throws {
    let context = ActionExecutionContext(action: Self.action)
    let id = try XCTUnwrap(context.next()).id
    let task = Task { @MainActor in
      try ActionExecutor.performMainThreadStep(context: context, id: id)
    }
    // This test holds MainActor until the queued task has been cancelled.
    task.cancel()

    do {
      _ = try await task.value
      XCTFail("A cancelled window dispatch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }

    let outcome = try ActionExecutor.performMainThreadStep(context: context, id: id)
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.diagnostic?.message, Self.missingDisplay)
    context.record(outcome.result, id: id, duration: .seconds(1))
    XCTAssertNil(context.next())
    XCTAssertEqual(context.report().outcome.finalResult, .failure(.notFound(Self.missingDisplay)))
  }

  func testCancellationAfterNativeWindowFailureSuppressesItsDiagnostic() async throws {
    let context = ActionExecutionContext(action: Self.action)
    let id = try XCTUnwrap(context.next()).id
    let logs = InvocationRecorder()
    let executor = ActionExecutor(configuration: .init(log: { _, _ in logs.record() }))
    let outcome = try await ActionExecutor.performMainThreadStep(context: context, id: id)
    XCTAssertNil(outcome.result)
    XCTAssertEqual(outcome.diagnostic?.message, Self.missingDisplay)

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await executor.checkedNativeStepResult(outcome)
    }
    do {
      _ = try await task.value
      XCTFail("Cancellation must take precedence over a native window failure")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(logs.invocationCount, 0)
  }

  private static var planWithFallback: ActionPlan {
    .init(
      steps: action.plan(for: .macOS).steps + [
        .init(method: .keyEvent(virtualKeyCode: 0), isFallback: true)
      ])
  }
}
