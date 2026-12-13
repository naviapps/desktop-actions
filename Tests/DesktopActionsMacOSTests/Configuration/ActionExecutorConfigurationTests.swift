import ApplicationServices
import DesktopActionsMacOS
import XCTest

@MainActor
final class ActionExecutorConfigurationTests: XCTestCase {
  func testDefaultConfigurationClosuresUseSystemSafeDefaults() async {
    let configuration = ActionExecutorConfiguration()
    let accessibility = await configuration.permissions.ensureControl(.accessibility)
    let syntheticKeys = await configuration.permissions.ensureControl(.syntheticKeyEvents)
    let automation = await configuration.permissions.ensureAutomation()

    XCTAssertEqual(accessibility, AXIsProcessTrusted())
    XCTAssertEqual(syntheticKeys, accessibility)
    XCTAssertTrue(automation)
    await configuration.permissions.onAutomationDenied(nil)
    await configuration.permissions.onScreenRecordingRequired()
  }

  func testLogLevelsRoundTripCodableRawValue() throws {
    for level in ActionExecutorConfiguration.LogLevel.allCases {
      let data = try JSONEncoder().encode(level)
      XCTAssertEqual(
        try JSONDecoder().decode(ActionExecutorConfiguration.LogLevel.self, from: data),
        level
      )
    }
  }

  func testLogLevelCasesAreCanonical() {
    XCTAssertEqual(
      ActionExecutorConfiguration.LogLevel.allCases,
      [
        .debug,
        .info,
        .warning,
        .error,
      ]
    )
  }

  func testLogLevelRawValuesAreCanonical() {
    XCTAssertEqual(
      ActionExecutorConfiguration.LogLevel.allCases.map(\.rawValue),
      [
        "debug",
        "info",
        "warning",
        "error",
      ]
    )
  }

  func testCustomLogHookIsUsed() {
    let recorder = LogRecorder()
    let configuration = ActionExecutorConfiguration(
      permissions: .init(),
      log: { level, message in
        recorder.record(level, message)
      }
    )

    configuration.log(.warning, "Permission check failed")

    XCTAssertTrue(recorder.contains(level: .warning, message: "Permission check failed"))
  }

  func testCustomPermissionHooksAreUsed() async {
    var controlContext: ActionExecutorConfiguration.Permissions.ControlContext?
    var automationHookCalled = false
    var automationDeniedErrorNumber: Int?
    var screenRecordingHookCalled = false

    let configuration = ActionExecutorConfiguration(
      permissions: .init(
        ensureControl: { context in
          controlContext = context
          return false
        },
        ensureAutomation: {
          automationHookCalled = true
          return false
        },
        onAutomationDenied: { appleScriptErrorNumber in
          automationDeniedErrorNumber = appleScriptErrorNumber
        },
        onScreenRecordingRequired: {
          screenRecordingHookCalled = true
        }
      )
    )

    let controlReady = await configuration.permissions.ensureControl(.syntheticKeyEvents)
    let automationReady = await configuration.permissions.ensureAutomation()
    await configuration.permissions.onAutomationDenied(-1743)
    await configuration.permissions.onScreenRecordingRequired()

    XCTAssertFalse(controlReady)
    XCTAssertFalse(automationReady)
    XCTAssertEqual(controlContext, .syntheticKeyEvents)
    XCTAssertTrue(automationHookCalled)
    XCTAssertEqual(automationDeniedErrorNumber, -1743)
    XCTAssertTrue(screenRecordingHookCalled)
  }
}
