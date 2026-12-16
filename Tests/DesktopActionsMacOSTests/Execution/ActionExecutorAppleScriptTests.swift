import ApplicationServices
import DesktopActions
import DesktopActionsMacOS
import XCTest

final class ActionExecutorAppleScriptTests: XCTestCase {
  func testNotificationCenterPreflightDenialsDoNotSendF8() async throws {
    let plan = replacingAppleScript(in: ActionRequest.showNotificationCenter.plan(for: .macOS))
    for permission in [ActionPermission.accessibility, .automation] {
      let keys = TestKeyEventPoster()
      let launcher = TestSystemEventsLauncher()
      let recovery = AutomationDeniedRecorder()
      let executor = ActionExecutor(
        configuration: .init(
          permissions: .init(
            ensureControl: { _ in permission != .accessibility },
            ensureAutomation: { permission != .automation },
            onAutomationDenied: recovery.record)),
        dependencies: makeActionExecutorDependencies(
          keyEventPoster: keys, systemEventsLauncher: launcher))

      let report = try await executor.execute(plan: plan)

      XCTAssertTrue(keys.postedEvents.isEmpty, "Notification Center must not send F8 on denial")
      XCTAssertEqual(report.finalResult, .failure(.permissionDenied(permission)))
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertFalse(report.didAttemptFallback)
      let launchCount = await launcher.invocationCount
      XCTAssertEqual(launchCount, permission == .automation ? 1 : 0)
      let recovered = await recovery.called
      let errorNumber = await recovery.appleScriptErrorNumber
      XCTAssertEqual(recovered, permission == .automation)
      XCTAssertNil(errorNumber)
    }
  }

  func testNotificationCenterKeepsPermittedScriptResultsWithoutSendingF8() async throws {
    let denied = Int(errAEEventNotPermitted)
    let notificationCenter = ActionRequest.showNotificationCenter.plan(for: .macOS)
    guard case .appleScript(let source, true, true)? = notificationCenter.steps.first?.method else {
      return XCTFail("Expected Notification Center to prepare Accessibility and System Events")
    }
    XCTAssertTrue(source.contains("NotificationCenter"))
    let cases: [(String, ActionResult, Int?)] = [
      ("return 1", .success, nil),
      (
        #"error "Fixture menu item unavailable" number 42"#,
        .failure(
          .appleScriptFailed(
            "AppleScript execution failed with AppleScript error number 42",
            appleScriptErrorNumber: 42)), nil
      ),
      (
        #"error "Fixture automation denied" number \#(denied)"#,
        .failure(.automationPermissionDenied(appleScriptErrorNumber: denied)), denied
      ),
    ]

    for (source, expected, expectedRecovery) in cases {
      let keys = TestKeyEventPoster()
      let recovery = AutomationDeniedRecorder()
      let executor = ActionExecutor(
        configuration: .init(
          permissions: .init(
            ensureControl: { _ in true },
            ensureAutomation: { true },
            onAutomationDenied: recovery.record)),
        dependencies: makeActionExecutorDependencies(keyEventPoster: keys))

      let report = try await executor.execute(
        plan: replacingAppleScript(in: notificationCenter, with: source))

      XCTAssertTrue(
        keys.postedEvents.isEmpty, "Notification Center must not send F8 after its script")
      XCTAssertEqual(report.finalResult, expected)
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertFalse(report.didAttemptFallback)
      let recovered = await recovery.called
      let errorNumber = await recovery.appleScriptErrorNumber
      XCTAssertEqual(recovered, expectedRecovery != nil)
      XCTAssertEqual(errorNumber, expectedRecovery)
    }
  }

  func testScriptWithoutSystemEventsReportsAutomationDenialWithoutLaunching() async throws {
    let recorder = AutomationDeniedRecorder()
    let launcher = TestSystemEventsLauncher(result: false)
    let denied = Int(errAEEventNotPermitted)
    let executor = ActionExecutor(
      configuration: .init(permissions: .init(onAutomationDenied: recorder.record)),
      dependencies: makeActionExecutorDependencies(systemEventsLauncher: launcher))
    let plan = ActionPlan(steps: [
      ownedAppleScriptStep(#"error "Fixture automation denied" number \#(denied)"#)
    ])

    let report = try await executor.execute(plan: plan)

    XCTAssertEqual(
      report.finalResult, .failure(.automationPermissionDenied(appleScriptErrorNumber: denied)))
    let recorded = await recorder.appleScriptErrorNumber
    let launchCount = await launcher.invocationCount
    XCTAssertEqual(recorded, denied)
    XCTAssertEqual(launchCount, 0)
  }

  func testAutomationDeniedDoesNotTriggerWhenLastErrorIsAccessibility() async throws {
    let recorder = AutomationDeniedRecorder()
    let denied = Int(errAEEventNotPermitted)
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureControl: { _ in false }, onAutomationDenied: recorder.record)),
      dependencies: makeActionExecutorDependencies())
    let plan = ActionPlan(steps: [
      ownedAppleScriptStep(#"error "Fixture automation denied" number \#(denied)"#),
      .init(method: .keyEvent(virtualKeyCode: 0, modifiers: [.command])),
    ])

    let report = try await executor.execute(plan: plan)

    XCTAssertEqual(
      report.attempts.first?.result,
      .failure(.automationPermissionDenied(appleScriptErrorNumber: denied)))
    XCTAssertEqual(report.finalResult, .failure(.permissionDenied(.accessibility)))
    let recovered = await recorder.called
    XCTAssertFalse(recovered)
  }

  func testToggleAppearancePreparesSystemEventsBeforeCheckingAutomation() async throws {
    let launcher = TestSystemEventsLauncher()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(
          ensureAutomation: { await launcher.invocationCount == 1 })),
      dependencies: makeActionExecutorDependencies(systemEventsLauncher: launcher))
    let appearance = ActionRequest.toggleAppearance.plan(for: .macOS)
    guard case .appleScript(let source, true, false)? = appearance.steps.first?.method else {
      return XCTFail("Expected appearance changes to prepare System Events")
    }
    XCTAssertTrue(source.contains("appearance preferences"))

    let outcome = try await executor.execute(plan: replacingAppleScript(in: appearance))

    XCTAssertEqual(outcome.finalResult, .success)
    let launchCount = await launcher.invocationCount
    XCTAssertEqual(launchCount, 1)
  }

  func testAccessibilityCheckerFailureDoesNotLaunchSystemEvents() async throws {
    let launcher = TestSystemEventsLauncher()
    let automationChecks = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(
          ensureControl: { _ in false },
          ensureAutomation: {
            automationChecks.record()
            return true
          })),
      dependencies: makeActionExecutorDependencies(systemEventsLauncher: launcher))
    let plan = ActionPlan(steps: [
      ownedAppleScriptStep("return 1", launchesSystemEvents: true, usesAccessibility: true)
    ])

    let outcome = try await executor.execute(plan: plan)

    XCTAssertEqual(outcome.finalResult, .failure(.permissionDenied(.accessibility)))
    let launchCount = await launcher.invocationCount
    XCTAssertEqual(launchCount, 0)
    XCTAssertEqual(automationChecks.invocationCount, 0)
  }

  func testAutomationCheckerFailureDoesNotExecuteScriptAfterPreparation() async throws {
    let logs = LogRecorder()
    let launcher = TestSystemEventsLauncher()
    let recovery = AutomationDeniedRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureAutomation: { false }, onAutomationDenied: recovery.record),
        log: logs.record),
      dependencies: makeActionExecutorDependencies(systemEventsLauncher: launcher))
    let plan = replacingAppleScript(in: ActionRequest.toggleAppearance.plan(for: .macOS))

    let outcome = try await executor.execute(plan: plan)

    XCTAssertEqual(outcome.finalResult, .failure(.permissionDenied(.automation)))
    XCTAssertEqual(outcome.attempts.count, 1)
    XCTAssertEqual(outcome.attempts.first?.result, .failure(.permissionDenied(.automation)))
    let launchCount = await launcher.invocationCount
    XCTAssertEqual(launchCount, 1)
    XCTAssertTrue(logs.contains(level: .warning, message: "Permission denied: automation"))
    let recovered = await recovery.called
    let errorNumber = await recovery.appleScriptErrorNumber
    XCTAssertTrue(recovered)
    XCTAssertNil(errorNumber)
  }

  func testSystemEventsLaunchFailureReturnsInternalErrorBeforeAppleScriptExecution() async throws {
    let launcher = TestSystemEventsLauncher(result: false)
    let automationChecks = InvocationRecorder()
    let logs = LogRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(
          ensureAutomation: {
            automationChecks.record()
            return true
          }),
        log: logs.record),
      dependencies: makeActionExecutorDependencies(systemEventsLauncher: launcher))
    let plan = ActionPlan(steps: [
      ownedAppleScriptStep("return 1", launchesSystemEvents: true)
    ])

    let outcome = try await executor.execute(plan: plan)

    XCTAssertEqual(outcome.finalResult, .failure(.internalError("System Events is not running")))
    XCTAssertTrue(logs.contains(level: .error, message: "System Events is not running"))
    let launchCount = await launcher.invocationCount
    XCTAssertEqual(launchCount, 1)
    XCTAssertEqual(automationChecks.invocationCount, 0)
  }

  func testCancellationDuringSystemEventsPreparationDoesNotCheckAutomationOrSendScript() async {
    let automationChecks = InvocationRecorder()
    let logs = InvocationRecorder()
    let executor = ActionExecutor(
      configuration: .init(
        permissions: .init(ensureAutomation: {
          automationChecks.record()
          return true
        }),
        log: { _, _ in logs.record() }),
      dependencies: makeActionExecutorDependencies(
        systemEventsLauncher: CancellingSystemEventsLauncher()))
    let plan = replacingAppleScript(in: ActionRequest.toggleAppearance.plan(for: .macOS))
    let task = Task { try await executor.execute(plan: plan) }

    do {
      _ = try await task.value
      XCTFail("Cancellation must stop before checking Automation")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(automationChecks.invocationCount, 0)
    XCTAssertEqual(logs.invocationCount, 0)
  }
}

private struct CancellingSystemEventsLauncher: SystemEventsLaunching {
  func ensureRunning() async -> Bool {
    withUnsafeCurrentTask { $0?.cancel() }
    return false
  }
}
