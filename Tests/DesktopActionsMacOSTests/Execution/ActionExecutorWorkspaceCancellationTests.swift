import DesktopActions
import DesktopActionsMacOS
import DesktopApplications
import Foundation
import XCTest

final class ActionExecutorWorkspaceCancellationTests: XCTestCase {
  func testCancelledWindowOverviewOpeningDoesNotRunKeyboardFallback() async {
    let started = expectation(description: "Mission Control opening")
    let workspace = SuspendedWorkspace(started: started)
    let keys = TestKeyEventPoster()
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(keyEventPoster: keys, workspace: workspace))
    let task = Task { try await executor.execute(.showWindowOverview) }
    await fulfillment(of: [started], timeout: 2)
    task.cancel()
    await workspace.release()
    do {
      _ = try await task.value
      XCTFail("Cancelled Mission Control must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertTrue(keys.postedEvents.isEmpty)
  }

  func testDeadlineDuringLaunchRetainsCapacityUntilCancellationIsAcknowledged() async throws {
    let runner = try ActionRunner(maximumConcurrentExecutions: 1, timeout: .milliseconds(200))
    let started = expectation(description: "launch before deadline")
    let acknowledged = expectation(description: "cancelled executor returned")
    let workspace = SuspendedWorkspace(started: started)
    let executor = ActionExecutor(
      dependencies: makeActionExecutorDependencies(workspace: workspace))
    let task = Task {
      await runner.run(.launchApplication("Example")) { action async throws(CancellationError) in
        defer { acknowledged.fulfill() }
        return try await executor.execute(action)
      }
    }
    await fulfillment(of: [started], timeout: 2)
    let delivery = await task.value
    XCTAssertEqual(delivery, .timedOut)
    let occupied = await runner.run(.copy) { _ in
      XCTFail("Launch has not acknowledged cancellation")
      return .init(attempts: [])
    }
    XCTAssertEqual(occupied, .busy)
    await workspace.release()
    await fulfillment(of: [acknowledged], timeout: 2)
  }

  func testCancellationWhileLaunchingDoesNotLogAnOrdinaryFailure() async {
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(workspace: CancellingWorkspace()))
    let task = Task { try await executor.execute(.launchApplication("Example")) }
    do {
      _ = try await task.value
      XCTFail("Cancelled launch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(logs.invocationCount, 0)
  }

  func testCancellationWhileOpeningURLFolderOrShortcutDoesNotLogOpenFailure() async {
    for action: ActionRequest in [
      .openURL("https://example.com"),
      .openFolder(FileManager.default.temporaryDirectory.path),
      .runShortcut("Example"),
    ] {
      let logs = InvocationRecorder()
      let executor = ActionExecutor(
        configuration: .init(log: { _, _ in logs.record() }),
        dependencies: makeActionExecutorDependencies(workspace: CancellingWorkspace()))
      let task = Task { try await executor.execute(action) }
      do {
        _ = try await task.value
        XCTFail("Cancelled workspace open must throw")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
      XCTAssertEqual(logs.invocationCount, 0)
    }
  }
}

private actor SuspendedWorkspace: WorkspaceControlling {
  let started: XCTestExpectation
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false

  init(started: XCTestExpectation) {
    self.started = started
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }

  func launchApplication(_: String) async -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    started.fulfill()
    if !released {
      await withCheckedContinuation { continuation = $0 }
    }
    return .failed(.unresolved)
  }

  func open(_: URL) async -> Bool { false }
}

private struct CancellingWorkspace: WorkspaceControlling {
  func launchApplication(_: String) async -> ApplicationRequestResult<ApplicationTargetLaunchError>
  {
    withUnsafeCurrentTask { $0?.cancel() }
    return .failed(.namedOpenFailed(.requestRejected))
  }

  func open(_: URL) async -> Bool {
    withUnsafeCurrentTask { $0?.cancel() }
    return false
  }
}
