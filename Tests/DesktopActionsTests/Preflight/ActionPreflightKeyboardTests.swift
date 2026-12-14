import Carbon
import DesktopActions
import XCTest

final class ActionPreflightKeyboardTests: XCTestCase {
  func testPublicShortcutValidationProjectsNativeResult() {
    XCTAssertTrue(ActionPreflight.isValidKeyboardShortcut("⌘K"))
    XCTAssertFalse(ActionPreflight.isValidKeyboardShortcut("cmd++c"))
    XCTAssertFalse(ActionPreflight.isValidKeyboardShortcut("f24"))
  }

  func testMacOSKeyboardPlanProjectsPhysicalKeysAndPermissions() {
    let expectations: [(String, UInt16, ActionModifiers)] = [
      ("  cmd+shift+p  ", UInt16(kVK_ANSI_P), [.command, .shift]),
      ("⌘⇧C", UInt16(kVK_ANSI_C), [.command, .shift]),
      ("fn forward-delete", UInt16(kVK_ForwardDelete), .function),
    ]
    for (shortcut, keyCode, modifiers) in expectations {
      let plan = ActionPreflight.plan(for: .keyboardShortcut(shortcut))
      XCTAssertEqual(
        plan.steps.map(\.method), [.keyEvent(virtualKeyCode: keyCode, modifiers: modifiers)])
      XCTAssertEqual(plan.permissionRequirements, .init(primary: [.accessibility], fallback: []))
    }
  }

  func testWindowsKeyboardPlanProjectsThePhysicalHIDUsage() {
    let plan = ActionRequest.keyboardShortcut("ctrl+page-down").plan(for: .windows)
    XCTAssertEqual(
      plan.steps.map(\.method), [.windowsPhysicalKey(usage: 0x4E, modifiers: .control)])
    XCTAssertTrue(plan.permissionRequirements.isEmpty)
  }
}
