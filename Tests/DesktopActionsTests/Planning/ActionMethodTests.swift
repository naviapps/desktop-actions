import DesktopActions
import Foundation
import XCTest

final class ActionMethodTests: XCTestCase {
  func testTextInstructionsCompareExactUTF8() {
    let composed = "caf\u{00E9}"
    let decomposed = "cafe\u{0301}"
    let instructions: [(String) -> ActionMethod] = [
      ActionMethod.invalidInput,
      ActionMethod.openURL,
      ActionMethod.openFolder,
      ActionMethod.launchApplication,
      ActionMethod.runShortcut,
      { .appleScript(source: $0, launchesSystemEvents: true, usesAccessibility: true) },
      { .screenCapture(arguments: ["-x", $0]) },
    ]
    for instruction in instructions {
      XCTAssertEqual(Set([instruction(composed), instruction(decomposed)]).count, 2)
    }
    XCTAssertNotEqual(
      ActionMethod.appleScript(
        source: composed, launchesSystemEvents: true, usesAccessibility: false),
      .appleScript(source: composed, launchesSystemEvents: true, usesAccessibility: true))
    XCTAssertNotEqual(
      ActionMethod.screenCapture(arguments: [composed, "-x"]),
      .screenCapture(arguments: ["-x", composed]))
  }

  func testPrerequisitesAreDerivedFromExecutionSemantics() {
    let expectations:
      [(method: ActionMethod, prerequisites: [ActionExecutionContext.Prerequisite])] = [
        (.keyEvent(virtualKeyCode: 1), [.syntheticKeyEvents]),
        (.macosEditingKey(letter: 0x61, shift: false), [.syntheticKeyEvents]),
        (
          .appleScript(
            source: "tell app",
            launchesSystemEvents: false,
            usesAccessibility: false
          ),
          [.automation]
        ),
        (
          .appleScript(
            source: "tell app",
            launchesSystemEvents: true,
            usesAccessibility: true
          ),
          [.accessibility, .startSystemEvents, .automation]
        ),
        (.openURL("https://example.com"), []),
        (.openFolder("/Applications"), []),
        (.launchApplication("Safari"), []),
        (.runShortcut("Morning Routine"), []),
        (.hideFrontmostApplication, []),
        (.terminateFrontmostApplication, []),
        (.windowing(.closeForegroundWindow), [.accessibility]),
        (.screenCapture(arguments: ["-x"]), [.screenRecording]),
        (
          .windowing(.moveFocusedWindow(.init(direction: .next))),
          [.accessibility]
        ),
      ]

    for expectation in expectations {
      let context = ActionExecutionContext(plan: .init(steps: [.init(method: expectation.method)]))
      XCTAssertEqual(
        context.next()?.prerequisites,
        expectation.prerequisites,
        "Unexpected preparation for \(expectation.method)"
      )
    }
  }

  func testPublicWindowMethodDecodingAppliesDefaultsAndRejectsUnknownRequestFields() throws {
    let decoder = JSONDecoder()
    let placement = Data(
      #"{"kind":"window-placement","request":{"placement":{"kind":"fill"},"inset":-8}}"#.utf8)
    let move = Data(#"{"kind":"window-move","request":{"direction":"next"}}"#.utf8)
    let invalid = Data(
      #"{"kind":"window-move","request":{"direction":"next","unknown":false}}"#.utf8)

    XCTAssertEqual(
      try decoder.decode(ActionMethod.self, from: placement),
      .windowing(.placeFocusedWindow(.init(placement: .fill))))
    XCTAssertEqual(
      try decoder.decode(ActionMethod.self, from: move),
      .windowing(.moveFocusedWindow(.init(direction: .next))))
    XCTAssertThrowsError(try decoder.decode(ActionMethod.self, from: invalid))
  }

  func testActionModifierRawValuesAreCanonical() {
    XCTAssertEqual(ActionModifiers.command.rawValue, 1 << 0)
    XCTAssertEqual(ActionModifiers.shift.rawValue, 1 << 1)
    XCTAssertEqual(ActionModifiers.option.rawValue, 1 << 2)
    XCTAssertEqual(ActionModifiers.control.rawValue, 1 << 3)
    XCTAssertEqual(ActionModifiers.function.rawValue, 1 << 4)
  }

  func testKeyEventConvenienceFactoryUsesEmptyModifiersByDefault() {
    let method = ActionMethod.keyEvent(virtualKeyCode: 12)

    switch method {
    case .keyEvent(let event):
      XCTAssertEqual(event.virtualKeyCode, 12)
      XCTAssertEqual(event.modifiers, [])
    default:
      XCTFail("Expected keyEvent")
    }
  }

  func testKeyEventConvenienceFactory() {
    let method = ActionMethod.keyEvent(virtualKeyCode: 12, modifiers: [.command])

    switch method {
    case .keyEvent(let event):
      XCTAssertEqual(event.virtualKeyCode, 12)
      XCTAssertEqual(event.modifiers, [.command])
    default:
      XCTFail("Expected keyEvent")
    }
  }
}
