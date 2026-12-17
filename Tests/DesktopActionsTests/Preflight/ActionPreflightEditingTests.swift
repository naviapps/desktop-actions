import DesktopActions
import XCTest

final class ActionPreflightEditingTests: XCTestCase {
  func testRedoPlansALogicalInstruction() {
    let plan = ActionPreflight.plan(for: .redo)
    let method = ActionMethod.macosEditingKey(letter: 0x7A, shift: true)
    XCTAssertEqual(plan.steps.map(\.method), [method])
    XCTAssertEqual(plan.permissionRequirements, .init(primary: [.accessibility], fallback: []))
  }
}
