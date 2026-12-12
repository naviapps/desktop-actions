import DesktopActions
import XCTest

final class ActionPreflightEditingTests: XCTestCase {
  func testRedoCarriesTheLogicalLetterOnlyWhenRunningAnAction() throws {
    assertSingleAccessibilityKeyEventPlan(
      .init(action: .redo, virtualKeyCode: 6, modifiers: [.command, .shift]))

    let run = ActionExecutionContext(action: .redo)
    let editing = try XCTUnwrap(run.next())
    XCTAssertEqual(editing.macosEditingLetter, 0x7A)
    XCTAssertEqual(editing.requiredPermissions, [.accessibility])
    XCTAssertEqual(
      editing.step.method, .keyEvent(.init(virtualKeyCode: 6, modifiers: [.command, .shift])))

    let planRun = ActionExecutionContext(plan: ActionPreflight.plan(for: .redo))
    let physical = try XCTUnwrap(planRun.next())
    XCTAssertEqual(physical.step, editing.step)
    XCTAssertNil(physical.macosEditingLetter)

    let shortcutRun = ActionExecutionContext(action: .keyboardShortcut("cmd+shift+z"))
    XCTAssertNil(try XCTUnwrap(shortcutRun.next()).macosEditingLetter)
  }
}
