import DesktopActions
import XCTest

@testable import DesktopActionsMacOS

final class ActionExecutorFrontmostApplicationCancellationTests: XCTestCase {
  func testCancellationWhileControllingFrontmostApplicationDoesNotLogNativeFailure() async {
    for method: ActionMethod in [.hideFrontmostApplication, .terminateFrontmostApplication] {
      let logs = InvocationRecorder()
      let executor = ActionExecutor(
        configuration: .init(log: { _, _ in logs.record() }),
        dependencies: makeActionExecutorDependencies(
          frontmostApplicationController: CancellingFrontmostApplicationController()))
      let task = Task {
        try await executor.execute(plan: .init(steps: [.init(method: method)]))
      }
      do {
        _ = try await task.value
        XCTFail("Cancelled application control must throw")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
      XCTAssertEqual(logs.invocationCount, 0)
    }
  }
}

private struct CancellingFrontmostApplicationController: FrontmostApplicationControlling {
  func hideFrontmostApplication() async -> ActionResult {
    withUnsafeCurrentTask { $0?.cancel() }
    return .failure(.internalError("Cancelled control reached the adapter"))
  }
  func terminateFrontmostApplication() async -> ActionResult {
    withUnsafeCurrentTask { $0?.cancel() }
    return .failure(.internalError("Cancelled control reached the adapter"))
  }
}
