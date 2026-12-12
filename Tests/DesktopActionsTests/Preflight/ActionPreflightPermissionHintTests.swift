import DesktopActions
import XCTest

final class ActionPreflightPermissionHintTests: XCTestCase {
  func testKindPermissionsIncludeFallbackAndHintsFollowPlanOrder() {
    XCTAssertEqual(
      ActionPreflight.permissions(forKind: .showDesktop),
      .init(primary: [.accessibility, .automation], fallback: [.accessibility])
    )
    XCTAssertEqual(
      ActionPreflight.permissionHints(forKind: .showDesktop),
      [
        .init(permission: .accessibility, reason: .accessibility),
        .init(permission: .automation, reason: .automationAppleEvents),
      ]
    )
  }

  func testPermissionHintsUseActionSpecificReasons() {
    XCTAssertEqual(
      ActionPreflight.permissionHints(for: .copy),
      [.init(permission: .accessibility, reason: .accessibilityKeyEvent)]
    )
    XCTAssertEqual(
      ActionPreflight.permissionHints(forKind: .windowMove),
      [.init(permission: .accessibility, reason: .accessibilityWindowing)]
    )
    XCTAssertEqual(
      ActionPreflight.permissionHints(forKind: .toggleAppearance),
      [.init(permission: .automation, reason: .automationAppleEvents)]
    )
    XCTAssertEqual(
      ActionPreflight.permissionHints(forKind: .captureScreenFull),
      [.init(permission: .screenRecording, reason: .screenRecordingCapture)]
    )
    XCTAssertTrue(ActionPreflight.permissionHints(for: .launchApplication("")).isEmpty)
  }
}
