import DesktopActions
import WindowManagement
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorWindowingTests: XCTestCase {
  func testCloseRequiresAccessibilityAndRequestsExactlyOneWindowClose() async throws {
    for trusted in [false, true] {
      let recorder = TestFocusedWindowController()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(ensureControl: { _ in trusted })),
        dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder }))
      let report = try await executor.execute(.closeForegroundWindow)
      XCTAssertEqual(
        report.finalResult, trusted ? .success : .failure(.permissionDenied(.accessibility)))
      XCTAssertEqual(recorder.recordedCloseCalls, trusted ? 1 : 0)
      XCTAssertEqual(recorder.recordedMinimizeCalls, 0)
      XCTAssertEqual(report.attempts.count, 1)
    }
  }

  func testCloseSkipsUnavailableWindowAndDoesNotFallbackWhenCloseIsUnsupported() async throws {
    let results: [ActionResult] = [
      .skipped(.noFocusedWindow),
      .failure(.internalError("Focused-window action failed: close is unsupported")),
    ]
    for result in results {
      let recorder = TestFocusedWindowController(result: result)
      let keys = TestKeyEventPoster()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(ensureControl: { _ in true })),
        dependencies: makeActionExecutorDependencies(
          keyEventPoster: keys, makeFocusedWindowController: { recorder }))
      let report = try await executor.execute(.closeForegroundWindow)
      XCTAssertEqual(report.finalResult, result)
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertEqual(recorder.recordedCloseCalls, 1)
      XCTAssertTrue(keys.postedEvents.isEmpty)
    }
  }

  func testMinimizeUsesRustPermissionPlanBeforeCallingWindowController() async throws {
    for trusted in [false, true] {
      let recorder = TestFocusedWindowController()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(ensureControl: { _ in trusted })),
        dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder }))
      let report = try await executor.execute(.minimizeFocusedWindow)
      XCTAssertEqual(
        report.finalResult, trusted ? .success : .failure(.permissionDenied(.accessibility)))
      XCTAssertEqual(recorder.recordedMinimizeCalls, trusted ? 1 : 0)
    }
  }

  func testMinimizeSkipsUnavailableFocusedWindow() async throws {
    let recorder = TestFocusedWindowController(result: .skipped(.noFocusedWindow))
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in true })),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder }))
    let report = try await executor.execute(.minimizeFocusedWindow)
    XCTAssertEqual(report.finalResult, .skipped(.noFocusedWindow))
  }

  func testToggleFullScreenRequiresAccessibilityAndMakesOneNativeRequestWithoutKeys() async throws {
    for trusted in [false, true] {
      let recorder = TestFocusedWindowController()
      let keys = TestKeyEventPoster()
      let factoryInvocations = InvocationRecorder()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(ensureControl: { _ in trusted })),
        dependencies: makeActionExecutorDependencies(
          keyEventPoster: keys,
          makeFocusedWindowController: {
            factoryInvocations.record()
            return recorder
          }))

      let report = try await executor.execute(.toggleFocusedWindowFullScreen)

      XCTAssertEqual(
        report.finalResult, trusted ? .success : .failure(.permissionDenied(.accessibility)))
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertEqual(factoryInvocations.invocationCount, trusted ? 1 : 0)
      XCTAssertEqual(recorder.recordedToggleFullScreenCalls, trusted ? 1 : 0)
      XCTAssertTrue(keys.postedEvents.isEmpty)
      XCTAssertTrue(keys.postedSystemKeys.isEmpty)
    }
  }

  func testToggleFullScreenPreservesNoWindowAndUnsupportedResultsWithoutFallback() async throws {
    let results: [ActionResult] = [
      .skipped(.noFocusedWindow),
      .failure(.internalError("Focused-window action failed: full screen is unsupported")),
    ]
    for result in results {
      let recorder = TestFocusedWindowController(result: result)
      let keys = TestKeyEventPoster()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(ensureControl: { _ in true })),
        dependencies: makeActionExecutorDependencies(
          keyEventPoster: keys, makeFocusedWindowController: { recorder }))

      let report = try await executor.execute(.toggleFocusedWindowFullScreen)

      XCTAssertEqual(report.finalResult, result)
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertEqual(recorder.recordedToggleFullScreenCalls, 1)
      XCTAssertTrue(keys.postedEvents.isEmpty)
      XCTAssertTrue(keys.postedSystemKeys.isEmpty)
    }
  }

  func testWindowingExecutionReturnsPermissionDeniedWhenAccessibilityUnavailable() async throws {
    let logs = LogRecorder()
    let factoryInvocations = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in false }),
        log: { level, message in logs.record(level, message) }
      ),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: {
        factoryInvocations.record()
        return TestFocusedWindowController()
      })
    )
    let plan = ActionPlan(steps: [
      .init(method: .windowing(.moveFocusedWindow(.init(direction: .next))))
    ])

    let outcome = try await executor.execute(plan: plan)

    XCTAssertEqual(outcome.finalResult, .failure(.permissionDenied(.accessibility)))
    XCTAssertEqual(factoryInvocations.invocationCount, 0)
    XCTAssertTrue(logs.contains(level: .warning, message: "Permission denied: accessibility"))
  }

  func testWindowPlacementSucceedsWhenControllerAcceptsRequest() async throws {
    let recorder = TestFocusedWindowController()
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in true })),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder })
    )
    let request = WindowPlacementRequest(
      placement: .grid(columns: 3, rows: 1, column: 0, row: 0, columnSpan: 2, rowSpan: 1),
      display: .orderedIndex(2),
      area: .full,
      inset: 16
    )

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(method: .windowing(.placeFocusedWindow(request)))
      ]))

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(recorder.recordedPlacement, request)
  }

  func testWindowMoveSucceedsWhenControllerAcceptsRequest() async throws {
    let recorder = TestFocusedWindowController()
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in true })),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder })
    )
    let request = WindowMoveRequest(direction: .previous, preservesRelativePosition: false)

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(method: .windowing(.moveFocusedWindow(request)))
      ]))

    XCTAssertEqual(outcome.finalResult, .success)
    XCTAssertEqual(recorder.recordedMove, request)
  }

  func testWindowingExecutionPreservesNativePermissionDenial() async throws {
    let logs = LogRecorder()
    let recorder = TestFocusedWindowController(result: .failure(.permissionDenied(.accessibility)))
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in true }),
        log: { level, message in logs.record(level, message) }
      ),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder })
    )

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(method: .windowing(.placeFocusedWindow(.init(placement: .fill))))
      ]))

    XCTAssertEqual(outcome.finalResult, .failure(.permissionDenied(.accessibility)))
    XCTAssertTrue(logs.contains(level: .warning, message: "Permission denied: accessibility"))
  }

  func testWindowMoveSkipsWhenNoFocusedWindowExists() async throws {
    let recorder = TestFocusedWindowController(result: .skipped(.noFocusedWindow))
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in true })),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder })
    )

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(
          method: .windowing(
            .moveFocusedWindow(.init(direction: .previous, preservesRelativePosition: false))))
      ]))

    XCTAssertEqual(outcome.finalResult, .skipped(.noFocusedWindow))
  }

  func testWindowingExecutionPreservesAndLogsNativeFailure() async throws {
    let logs = LogRecorder()
    let diagnostic = "The focused window stopped responding"
    let result = ActionResult.failure(.internalError(diagnostic))
    let recorder = TestFocusedWindowController(result: result)
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in true }),
        log: { level, message in logs.record(level, message) }
      ),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: { recorder })
    )

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(method: .windowing(.placeFocusedWindow(.init(placement: .fill))))
      ]))

    XCTAssertEqual(outcome.finalResult, result)
    XCTAssertTrue(logs.contains(level: .error, message: diagnostic))
  }

  func testWindowPlacementMapsMissingScreenToNotFound() async throws {
    let logs = LogRecorder()
    // macOS display identifiers are 32-bit. This request can never reach an AX write.
    let placement = WindowPlacementRequest(placement: .fill, display: .displayIdentifier(.max))
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in true }),
        log: { level, message in logs.record(level, message) }
      ),
      dependencies: makeActionExecutorDependencies(makeFocusedWindowController: nil)
    )

    let outcome = try await executor.execute(
      plan: ActionPlan(steps: [
        ActionStep(method: .windowing(.placeFocusedWindow(placement)))
      ]))

    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure")
    }
    XCTAssertEqual(error.code, .notFound)
    let diagnostic = "Window screen not found: displayIdentifier(\(UInt64.max))"
    XCTAssertEqual(error.diagnosticMessage, diagnostic)
    XCTAssertTrue(logs.contains(level: .error, message: diagnostic))
    let attempt = try XCTUnwrap(outcome.attempts.first)
    XCTAssertEqual(attempt.result, outcome.finalResult)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(attempt.durationSeconds), 0)
  }
}
