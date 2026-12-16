import DesktopActions
import WindowManagement
import XCTest

final class ActionPropertiesTests: XCTestCase {
  func testActionKindMatchesEveryActionCase() {
    let cases = ActionTestFixtures.actionKindCases

    XCTAssertEqual(cases.count, ActionKind.allCases.count)
    XCTAssertEqual(Set(cases.map(\.kind)), Set(ActionKind.allCases))
    for (action, kind) in cases {
      XCTAssertEqual(action.kind, kind)
    }
  }

  func testActionInputIsNilForInputFreeActions() {
    let inputFreeActions = ActionTestFixtures.actionKindCases.filter {
      !$0.kind.inputDescriptor.requiresInput
    }

    for (action, _) in inputFreeActions {
      XCTAssertNil(action.input, "\(action) should not expose input")
    }
  }

  func testActionInputRejectsBlankStringValues() {
    XCTAssertNil(ActionRequest.openURL("").input)
    XCTAssertNil(ActionRequest.openURL(" \n\t ").input)
    XCTAssertNil(ActionRequest.openURL("\u{00A0}\u{2009}").input)
  }

  func testTextInputAccessorPreservesExactBytesWithinTrimmedText() {
    let text = "cafe\u{0301}\0\u{200B}/"
    XCTAssertEqual(ActionRequest.openURL("\u{00A0}\(text)\u{2009}").input, .string(text))
    XCTAssertEqual(ActionRequest.openURL(text).input, .string(text))

    let leadingCombiningMark = "\u{0301}日本語"
    XCTAssertEqual(
      ActionRequest.openURL(" \(leadingCombiningMark)\u{2009}").input,
      .string(leadingCombiningMark))
  }

  func testTextRequestIdentityKeepsCanonicalVariantsAndRawWhitespaceDistinct() {
    let composed = "caf\u{00E9}"
    let decomposed = "cafe\u{0301}"
    let makeActions: [(String) -> ActionRequest] = [
      ActionRequest.keyboardShortcut, ActionRequest.openURL, ActionRequest.launchApplication,
      ActionRequest.runShortcut, ActionRequest.openFolder,
    ]

    XCTAssertEqual(
      Set(makeActions.map { $0(composed).kind }),
      Set(ActionKind.allCases.filter { $0.inputDescriptor.shape == .string })
    )
    for makeAction in makeActions {
      let original = makeAction(composed)
      let replacement = makeAction(decomposed)
      let spaced = makeAction(" \(composed) ")
      var drafts = [original: "original"]
      drafts[spaced] = "spaced"
      drafts[replacement] = "edited"

      XCTAssertEqual(original, makeAction(composed))
      XCTAssertNotEqual(original, replacement)
      XCTAssertNotEqual(original, spaced)
      XCTAssertEqual(original.input, .string(composed))
      XCTAssertEqual(spaced.input, .string(composed))
      XCTAssertEqual(drafts.count, 3)
      XCTAssertEqual(drafts[makeAction(composed)], "original")
      XCTAssertEqual(drafts[makeAction(decomposed)], "edited")
    }
  }

  func testActionInputPreservesWindowRequests() {
    let placement = WindowPlacementRequest(
      placement: .grid(columns: 2, rows: 1, column: 0, row: 0, columnSpan: 1, rowSpan: 1))
    let move = WindowMoveRequest(direction: .next, preservesRelativePosition: false)

    XCTAssertEqual(ActionRequest.windowPlacement(placement).input, .windowPlacement(placement))
    XCTAssertEqual(ActionRequest.windowMove(move).input, .windowMove(move))
  }
}
