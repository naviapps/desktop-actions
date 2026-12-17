import DesktopActions
import Foundation
import XCTest

final class ActionCodingTests: XCTestCase {
  func testEncodesWithKindKey() throws {
    let data = try JSONEncoder().encode(ActionRequest.copy)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    XCTAssertEqual(object?["kind"] as? String, "action.editing.copy")
    XCTAssertNil(object?["input"])
  }

  func testEncodesInputForStringInputActions() throws {
    let action = ActionRequest.openURL("  https://example.com  ")
    let data = try JSONEncoder().encode(action)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    XCTAssertEqual(object?["kind"] as? String, "action.workspace.open-url")
    XCTAssertEqual(object?["input"] as? String, "https://example.com")
    let sorted = JSONEncoder()
    sorted.outputFormatting = .sortedKeys
    XCTAssertEqual(
      try ActionCodec.encode(action, encoder: sorted),
      try ActionCodec.encode(.openURL("https://example.com"), encoder: sorted))
  }

  func testEncodesInputForWindowPlacementActions() throws {
    let action = try ActionTestFixtures.windowAction(
      .windowPlacement, input: ActionTestFixtures.gridPlacement)
    let data = try JSONEncoder().encode(action)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let input = object?["input"] as? [String: Any]
    let placement = input?["placement"] as? [String: Any]
    let screen = input?["screen"] as? [String: Any]

    XCTAssertEqual(object?["kind"] as? String, "action.window.placement")
    XCTAssertEqual(placement?["kind"] as? String, "grid")
    XCTAssertEqual(placement?["columns"] as? Int, 2)
    XCTAssertEqual(placement?["rows"] as? Int, 1)
    XCTAssertEqual(placement?["column"] as? Int, 0)
    XCTAssertEqual(placement?["row"] as? Int, 0)
    XCTAssertEqual(placement?["columnSpan"] as? Int, 1)
    XCTAssertEqual(placement?["rowSpan"] as? Int, 1)
    XCTAssertEqual(screen?["kind"] as? String, "containing-window")
    XCTAssertEqual(input?["area"] as? String, "visible")
    XCTAssertEqual(input?["inset"] as? Double, 0)
  }

  func testEncodesInputForWindowMoveActions() throws {
    let action = try ActionTestFixtures.windowAction(
      .windowMove, input: #"{"direction":"next","preservesRelativePosition":false}"#)
    let data = try JSONEncoder().encode(action)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let input = object?["input"] as? [String: Any]

    XCTAssertEqual(object?["kind"] as? String, "action.window.move")
    XCTAssertEqual(input?["direction"] as? String, "next")
    XCTAssertEqual(input?["preservesRelativePosition"] as? Bool, false)
  }

  func testEncodeRejectsBlankStringInput() {
    XCTAssertThrowsError(try JSONEncoder().encode(ActionRequest.openURL("  "))) { error in
      guard case .invalidValue(_, let context)? = error as? EncodingError else {
        return XCTFail("Expected an encoding failure, got \(error)")
      }
      XCTAssertEqual(
        context.underlyingError as? ActionCodecError,
        .invalidData("String input must not be empty."))
    }
  }

  func testEncodingRejectsInvalidDraftInput() throws {
    let move = try ActionTestFixtures.windowInput(.windowMove, value: #"{"direction":"next"}"#)
    let drafts: [ActionRequest] = [
      .init(kind: .copy, rawInput: .string("unexpected input")),
      .init(kind: .openURL),
      .init(kind: .windowPlacement, rawInput: move),
    ]
    for draft in drafts {
      XCTAssertThrowsError(try ActionCodec.encode(draft))
    }
  }

  func testValidationInputRetainsUnnormalizedStringsInABatch() throws {
    let valid = ActionRequest.openURL("  https://example.com  ")
    let blank = ActionRequest.openURL("  ")
    let data = try JSONEncoder().encode([valid.validationInput, blank.validationInput])
    let values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: String]])
    XCTAssertEqual(
      values,
      [
        ["kind": "action.workspace.open-url", "input": "  https://example.com  "],
        ["kind": "action.workspace.open-url", "input": "  "],
      ])

    let normalized = try ActionCodec.decodeRequest(JSONEncoder().encode(valid.validationInput))
    XCTAssertEqual(normalized, .openURL("https://example.com"))
    XCTAssertThrowsError(
      try ActionCodec.decodeRequest(JSONEncoder().encode(blank.validationInput)))
  }

  func testValidationInputUsesTheExistingShapeForInputFreeAndTypedActions() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let actions: [ActionRequest] = try [
      .copy,
      ActionTestFixtures.windowAction(.windowPlacement, input: #"{"placement":{"kind":"fill"}}"#),
      ActionTestFixtures.windowAction(
        .windowMove, input: #"{"direction":"next","preservesRelativePosition":false}"#),
    ]
    for action in actions {
      let input = try encoder.encode(action.validationInput)
      XCTAssertEqual(input, try encoder.encode(action))
      XCTAssertEqual(try ActionCodec.decodeRequest(input), action)
    }
  }

  func testDistinctURLPathsSurviveCoding() throws {
    let composed = ActionRequest.openURL("https://example.invalid/caf\u{00E9}")
    let decomposed = ActionRequest.openURL("https://example.invalid/cafe\u{0301}")
    let first = try ActionCodec.decode(ActionCodec.encode(composed))
    let second = try ActionCodec.decode(ActionCodec.encode(decomposed))

    XCTAssertEqual(first, composed)
    XCTAssertEqual(second, decomposed)
    XCTAssertNotEqual(first, second)
  }

  func testDecodesTrimmedStringInput() throws {
    let data = Data(#"{"kind":"action.workspace.open-url","input":"  https://example.com  "}"#.utf8)

    XCTAssertEqual(
      try JSONDecoder().decode(ActionRequest.self, from: data),
      .openURL("https://example.com")
    )
  }

  func testDecodeRejectsBlankStringInput() {
    let data = Data(#"{"kind":"action.workspace.open-url","input":"  "}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }

  func testDecodeRequiresInputForInputRequiringAction() {
    let data = Data(#"{"kind":"action.workspace.open-url"}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }

  func testDecodeRejectsNullInputForInputRequiringAction() {
    let data = Data(#"{"kind":"action.workspace.open-url","input":null}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }

  func testDecodeRejectsInputForInputFreeAction() {
    let data = Data(#"{"kind":"action.editing.copy","input":"unexpected"}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }

  func testDecodeRejectsUnknownActionFields() {
    let data = Data(#"{"kind":"action.editing.copy","metadata":{}}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }

  func testDecodeRejectsNullInputForInputFreeAction() {
    let data = Data(#"{"kind":"action.editing.copy","input":null}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(ActionRequest.self, from: data))
  }
}
