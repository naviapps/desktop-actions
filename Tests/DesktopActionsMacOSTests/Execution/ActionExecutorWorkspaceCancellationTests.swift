import DesktopActions
import DesktopActionsMacOS
import DesktopApplications
import Foundation
import XCTest

final class ActionExecutorWorkspaceCancellationTests: XCTestCase {
  func testCancellationAtEitherWorkspaceOperationStopsLaunchAndFallback() async {
    for (input, operation, expected) in [
      ("Example", WorkspaceOperation.name, [WorkspaceOperation.name]),
      ("Example", .registered, [.name, .registered]),
      ("com.example.app", .registered, [.registered]),
      ("com.example.app", .name, [.registered, .name]),
    ] {
      for found in [false, true] {
        let started = expectation(description: "workspace \(input) \(operation) \(found)")
        let workspace = SuspendedWorkspace(operation: operation, found: found, started: started)
        let executor = ActionExecutor(
          dependencies: makeActionExecutorDependencies(workspace: workspace))
        let task = Task { try await executor.execute(.launchApplication(input)) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        await workspace.release()
        do {
          _ = try await task.value
          XCTFail("Cancelled application opening must throw")
        } catch {
          XCTAssertTrue(error is CancellationError)
        }
        let trace = await workspace.trace
        XCTAssertEqual(trace, expected.map(\.rawValue), "\(input), \(operation), found=\(found)")
      }
    }
  }

  func testCancelledWindowOverviewOpeningDoesNotRunKeyboardFallback() async {
    let started = expectation(description: "Mission Control opening")
    let workspace = SuspendedWorkspace(operation: .registered, found: false, started: started)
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
    let trace = await workspace.trace
    XCTAssertEqual(trace, [WorkspaceOperation.registered.rawValue])
    XCTAssertTrue(keys.postedEvents.isEmpty)
  }

  func testDeadlineDuringDiscoveryRetainsCapacityAndNeverLaunchesAfterRelease() async throws {
    let runner = try ActionRunner(maximumConcurrentExecutions: 1, timeout: .milliseconds(200))
    let started = expectation(description: "lookup before deadline")
    let acknowledged = expectation(description: "cancelled executor returned")
    let workspace = SuspendedWorkspace(operation: .name, found: true, started: started)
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
      XCTFail("Lookup has not acknowledged cancellation")
      return .init(attempts: [])
    }
    XCTAssertEqual(occupied, .busy)
    await workspace.release()
    await fulfillment(of: [acknowledged], timeout: 2)
    let trace = await workspace.trace
    XCTAssertEqual(trace, [WorkspaceOperation.name.rawValue])
  }

  func testCancellationWhileOpeningDoesNotLogAnOrdinaryLaunchFailure() async {
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(workspace: CancellingLaunchWorkspace()))
    let task = Task { try await executor.execute(.launchApplication("Example")) }
    do {
      _ = try await task.value
      XCTFail("Cancelled launch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(logs.invocationCount, 0)
  }

  func testCancellationWhileRegisteredOpeningReportsAFailureDoesNotLogOrTryANamedApp() async {
    let nameLookups = InvocationRecorder()
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(
        workspace: CancellingLaunchWorkspace(nameLookups: nameLookups)))
    let task = Task { try await executor.execute(.launchApplication("com.example.app")) }

    do {
      _ = try await task.value
      XCTFail("Cancelled registered launch must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(nameLookups.invocationCount, 0)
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
        dependencies: makeActionExecutorDependencies(workspace: CancellingLaunchWorkspace()))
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

private enum WorkspaceOperation: String, Sendable {
  case name, registered
}

/// The configured operation waits for an explicit release before returning.
private actor SuspendedWorkspace: WorkspaceControlling {
  let operation: WorkspaceOperation
  let found: Bool
  let started: XCTestExpectation
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false
  private(set) var trace: [String] = []

  init(operation: WorkspaceOperation, found: Bool, started: XCTestExpectation) {
    self.operation = operation
    self.found = found
    self.started = started
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }

  private func wait(for operation: WorkspaceOperation) async -> Bool {
    trace.append(operation.rawValue)
    guard operation == self.operation else { return false }
    started.fulfill()
    if !released {
      await withCheckedContinuation { continuation = $0 }
    }
    return found
  }

  func urlForApplication(named _: String) async -> URL? {
    await wait(for: .name) ? URL(fileURLWithPath: "/fixture/Example.app") : nil
  }

  func openRegisteredApplication(bundleIdentifier _: String)
    async -> ApplicationRequestResult<ApplicationLaunchError>
  {
    await wait(for: .registered) ? .requestAccepted : .failed(.installedApplicationNotFound)
  }

  func open(_: URL) async -> Bool {
    trace.append("open")
    return true
  }
  func openApplication(
    at _: URL, allowsRunningApplicationSubstitution _: Bool
  ) async -> Bool {
    trace.append("launch")
    return true
  }
}

private struct CancellingLaunchWorkspace: WorkspaceControlling {
  var nameLookups: InvocationRecorder?

  func urlForApplication(named _: String) async -> URL? {
    nameLookups?.record()
    return URL(fileURLWithPath: "/fixture/Example.app")
  }

  func openRegisteredApplication(bundleIdentifier _: String)
    async -> ApplicationRequestResult<ApplicationLaunchError>
  {
    withUnsafeCurrentTask { $0?.cancel() }
    return .failed(.applicationBundleNotFound)
  }
  func open(_: URL) async -> Bool {
    withUnsafeCurrentTask { $0?.cancel() }
    return false
  }
  func openApplication(
    at _: URL, allowsRunningApplicationSubstitution _: Bool
  ) async -> Bool {
    withUnsafeCurrentTask { $0?.cancel() }
    return false
  }
}
