import DesktopActions
import XCTest

final class ActionPreflightEditingTests: XCTestCase {
  func testRedoKeepsTheLogicalInstructionInInspectionAndExecution() throws {
    let plan = ActionPreflight.plan(for: .redo)
    let method = ActionMethod.macosEditingKey(letter: 0x7A, shift: true)
    XCTAssertEqual(plan.steps.map(\.method), [method])
    XCTAssertEqual(plan.permissionRequirements, .init(primary: [.accessibility], fallback: []))

    for run in [ActionExecutionContext(action: .redo), ActionExecutionContext(plan: plan)] {
      let next = try XCTUnwrap(run.next(includeStep: true))
      XCTAssertEqual(next.step?.method, method)
      XCTAssertEqual(next.dispatch, .editing)
      XCTAssertEqual(next.prerequisites, [.syntheticKeyEvents])
    }

    let shortcutRun = ActionExecutionContext(action: .keyboardShortcut("cmd+shift+z"))
    XCTAssertEqual(
      try XCTUnwrap(shortcutRun.next(includeStep: true)).step?.method,
      .keyEvent(virtualKeyCode: 6, modifiers: [.command, .shift]))
  }
}
