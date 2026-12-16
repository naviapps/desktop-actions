import DesktopActions
import DesktopActionsMacOS
import XCTest

@MainActor
final class ActionExecutorCancellationTests: XCTestCase {
  func testCancelledExecutionDoesNotRequestPermissionsOrPostEvents() async {
    let poster = TestKeyEventPoster()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in
          XCTFail("A cancelled execution must not ask for access")
          return true
        })), dependencies: makeActionExecutorDependencies(keyEventPoster: poster))
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await executor.execute(.copy)
    }
    do {
      _ = try await task.value
      XCTFail("A cancelled execution must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertTrue(poster.postedEvents.isEmpty)
  }

  func testCancellationWhileCheckingPermissionDoesNotRunTheActionOrFallback() async {
    let poster = TestKeyEventPoster()
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(
          ensureControl: { _ in true },
          ensureAutomation: {
            withUnsafeCurrentTask { $0?.cancel() }
            return true
          }),
        log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(keyEventPoster: poster))
    let plan = replacingAppleScript(in: ActionRequest.showDesktop.plan(for: .macOS))
    let task = Task { try await executor.execute(plan: plan) }
    do {
      _ = try await task.value
      XCTFail("Cancellation after a permission check must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(logs.invocationCount, 0)
    XCTAssertTrue(poster.postedEvents.isEmpty)
  }
}
