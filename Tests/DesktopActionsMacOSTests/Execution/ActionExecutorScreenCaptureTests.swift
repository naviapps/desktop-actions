import DesktopActions
import DesktopActionsMacOS
import XCTest

final class ActionExecutorScreenCaptureTests: XCTestCase {
  func testScreenCaptureCallsRecoveryHookWhenAccessCheckFails() async throws {
    let logs = LogRecorder()
    let tracker = ScreenRecordingTracker()
    let executor = ActionExecutor(
      configuration: ActionExecutorConfiguration(
        permissions: .init(
          onScreenRecordingRequired: {
            await tracker.markRequested()
          }),
        log: { level, message in logs.record(level, message) }
      ),
      dependencies: makeActionExecutorDependencies(
        screenCaptureAccessChecker: TestScreenCaptureAccessChecker(result: false)
      )
    )

    let outcome = try await executor.execute(.captureScreenFull)
    guard case .failure(let error) = outcome.finalResult else {
      return XCTFail("Expected failure, got: \(outcome.finalResult)")
    }
    XCTAssertEqual(error.code, .permissionDenied)
    XCTAssertEqual(error.permission, .screenRecording)
    let requested = await tracker.wasRequested
    XCTAssertTrue(requested)
    XCTAssertTrue(logs.contains(level: .warning, message: "Permission denied: screen-recording"))
  }

  func testGuardedScreenCaptureRejectsBeforeCallingPermissionRecovery() async {
    for action: ActionRequest in [
      .captureScreenFull, .captureScreenSelection, .captureScreenWindow,
    ] {
      let recovery = InvocationRecorder()
      let executor = ActionExecutor(
        configuration: .init(permissions: .init(onScreenRecordingRequired: { recovery.record() })),
        dependencies: makeActionExecutorDependencies(
          screenCaptureAccessChecker: TestScreenCaptureAccessChecker(result: false)))

      do {
        _ = try await executor.execute(action, beforeStep: { false })
        XCTFail("Expected cancellation from the rejected approval")
      } catch {
        XCTAssertEqual(recovery.invocationCount, 0)
      }
    }
  }

  func testGuardedScreenCaptureRechecksApprovalAfterPermissionRecovery() async {
    for revokeDuringRecovery in [false, true] {
      let tracker = ScreenRecordingTracker()
      let checks = InvocationRecorder()
      let executor = ActionExecutor(
        configuration: .init(
          permissions: .init(onScreenRecordingRequired: { await tracker.markRequested() })),
        dependencies: makeActionExecutorDependencies(
          screenCaptureAccessChecker: TestScreenCaptureAccessChecker(result: false)))

      do {
        let outcome = try await executor.execute(
          .captureScreenFull,
          beforeStep: {
            checks.record()
            let requested = await tracker.wasRequested
            return !revokeDuringRecovery || !requested
          })
        XCTAssertFalse(revokeDuringRecovery)
        guard case .failure(let error) = outcome.finalResult else {
          return XCTFail("Expected Screen Recording denial")
        }
        XCTAssertEqual(error.code, .permissionDenied)
        XCTAssertEqual(error.permission, .screenRecording)
      } catch {
        XCTAssertTrue(revokeDuringRecovery)
      }
      let requested = await tracker.wasRequested
      XCTAssertTrue(requested)
      XCTAssertEqual(checks.invocationCount, 2)
    }
  }
}

private actor ScreenRecordingTracker {
  private(set) var requested = false

  func markRequested() {
    requested = true
  }

  var wasRequested: Bool {
    requested
  }
}
