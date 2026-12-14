import DesktopActions
import XCTest

struct KeyEventPlanExpectation {
  let action: ActionRequest
  let virtualKeyCode: UInt16
  let modifiers: ActionModifiers

  init(action: ActionRequest, virtualKeyCode: UInt16, modifiers: ActionModifiers = []) {
    self.action = action
    self.virtualKeyCode = virtualKeyCode
    self.modifiers = modifiers
  }
}

extension XCTestCase {
  func assertKeyEventStep(
    _ step: ActionStep?,
    matches expectation: KeyEventPlanExpectation,
    isFallback: Bool = false,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard let step else {
      return XCTFail("Expected keyEvent step for \(expectation.action)", file: file, line: line)
    }

    guard case .keyEvent(let event) = step.method else {
      return XCTFail("Expected keyEvent for \(expectation.action)", file: file, line: line)
    }

    XCTAssertEqual(step.isFallback, isFallback, file: file, line: line)
    XCTAssertEqual(event.virtualKeyCode, expectation.virtualKeyCode, file: file, line: line)
    XCTAssertEqual(event.modifiers, expectation.modifiers, file: file, line: line)
  }
}
