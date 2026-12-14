import DesktopActions
import XCTest

final class ActionPreflightPermissionHintTests: XCTestCase {
  func testKindPermissionsIncludeFallbackAndHintsFollowPlanOrder() {
    let preview = ActionPreflight.inspectKind(.showDesktop)
    XCTAssertEqual(
      preview.permissionRequirements,
      .init(primary: [.accessibility, .automation], fallback: [.accessibility])
    )
    XCTAssertEqual(
      preview.permissionHints,
      [
        .init(permission: .accessibility, reason: .accessibility),
        .init(permission: .automation, reason: .automationAppleEvents),
      ]
    )
  }

  func testPermissionHintsUseActionSpecificReasons() {
    XCTAssertEqual(
      ActionRequest.copy.plan(for: .macOS).permissionHints,
      [.init(permission: .accessibility, reason: .accessibilityKeyEvent)]
    )
    XCTAssertEqual(
      ActionPreflight.inspectKind(.windowMove).permissionHints,
      [.init(permission: .accessibility, reason: .accessibilityWindowing)]
    )
    XCTAssertEqual(
      ActionPreflight.inspectKind(.toggleAppearance).permissionHints,
      [.init(permission: .automation, reason: .automationAppleEvents)]
    )
    XCTAssertEqual(
      ActionPreflight.inspectKind(.captureScreenFull).permissionHints,
      [.init(permission: .screenRecording, reason: .screenRecordingCapture)]
    )
    let invalid = ActionRequest.launchApplication("").plan(for: .macOS)
    XCTAssertFalse(invalid.isExecutable)
    XCTAssertTrue(invalid.permissionHints.isEmpty)
  }
}
