import DesktopActions
import XCTest

final class ActionInputCodingTests: XCTestCase {
  func testTypedInputsProjectCanonicalNativeValuesAfterRoundtrip() throws {
    struct Placement: Decodable {
      struct Screen: Decodable { let displayIdentifier: UInt64 }
      let screen: Screen
    }
    let placement = try ActionTestFixtures.windowInput(
      .windowPlacement,
      value:
        #"{"placement":{"kind":"fill"},"screen":{"kind":"display-identifier","displayIdentifier":18446744073709551615}}"#
    )
    let move = try ActionTestFixtures.windowInput(
      .windowMove, value: #"{"direction":"previous","preservesRelativePosition":false}"#)
    let cases: [(input: ActionInput, expected: ActionInput)] = [
      (.string(" \thttps://example.com \n"), .string("https://example.com")),
      (placement, placement),
      (move, move),
    ]
    for (input, expected) in cases {
      let encoded = try JSONEncoder().encode(input)
      XCTAssertEqual(try ActionCodec.decodeInput(encoded), expected)
      let decoded = try JSONDecoder().decode(ActionInput.self, from: encoded)
      XCTAssertEqual(decoded, expected)
    }
    guard case .window(let input) = placement else {
      return XCTFail("Expected a window placement input")
    }
    XCTAssertEqual(try input.decode(Placement.self).screen.displayIdentifier, UInt64.max)
  }

  func testTaggedWindowInputsProjectRustDefaults() throws {
    struct Placement: Decodable {
      struct Kind: Decodable { let kind: String }
      let placement: Kind
      let screen: Kind
      let area: String
      let inset: Double
    }
    let placement = Data(
      #"{"shape":"window-placement","value":{"placement":{"kind":"fill"}}}"#.utf8)
    let move = Data(#"{"shape":"window-move","value":{"direction":"previous"}}"#.utf8)
    let placementInput = try ActionCodec.decodeInput(placement)
    let moveInput = try ActionCodec.decodeInput(move)
    guard case .window(let placementWindow) = placementInput,
      case .window(let moveWindow) = moveInput
    else { return XCTFail("Expected window placement and move inputs") }

    let request = try placementWindow.decode(Placement.self)
    XCTAssertEqual(request.placement.kind, "fill")
    XCTAssertEqual(request.screen.kind, "containing-window")
    XCTAssertEqual(request.area, "visible")
    XCTAssertEqual(request.inset, 0)
    XCTAssertEqual(
      try moveWindow.decode(WindowMoveFields.self),
      WindowMoveFields(direction: "previous", preservesRelativePosition: true))
    XCTAssertEqual(
      try JSONDecoder().decode(ActionInput.self, from: placement), placementInput)
    XCTAssertEqual(try JSONDecoder().decode(ActionInput.self, from: move), moveInput)
  }

  private struct Point: Decodable {
    let kind: String
    let x: Double
    let y: Double
  }

  private struct CenteredPlacementFields: Decodable {
    struct Placement: Decodable {
      let kind: String
      let widthRatio: Double
      let heightRatio: Double
    }
    let placement: Placement
    let screen: Point
    let inset: Double
  }

  func testTaggedInputPreservesRustTextAndWindowProjection() throws {
    let text = "e\u{0301} 日本語🙂\u{200B}"
    let string = Data(#"{"shape":"string","value":"  \#(text)  "}"#.utf8)
    XCTAssertEqual(try ActionCodec.decodeInput(string), .string(text))
    XCTAssertEqual(try JSONDecoder().decode(ActionInput.self, from: string), .string(text))

    let placement = """
      {
        "shape": "window-placement",
        "value": {
          "placement": {"kind": "centered", "widthRatio": -0.0, "heightRatio": 5e-324},
          "screen": {"kind": "point", "x": -0.0, "y": 1.2345678901234567},
          "inset": -0.0
        }
      }
      """
    let metadata = Data(
      #"{"name":"window","description":"Window target.","exampleInput":\#(placement)}"#.utf8)
    let decoder = JSONDecoder()
    for input in [
      try ActionCodec.decodeInput(Data(placement.utf8)),
      try decoder.decode(ActionInput.self, from: Data(placement.utf8)),
      try decoder.decode(ActionInputParameter.self, from: metadata).exampleInput,
    ] {
      guard case .window(let window) = input else {
        return XCTFail("Expected a window placement input")
      }
      let request = try window.decode(CenteredPlacementFields.self)
      XCTAssertEqual(request.placement.kind, "centered")
      XCTAssertEqual(request.screen.kind, "point")
      XCTAssertEqual(request.screen.x.bitPattern, Double(0).bitPattern)
      XCTAssertEqual(request.screen.y, 1.2345678901234567)
      XCTAssertEqual(request.placement.widthRatio.bitPattern, Double(0).bitPattern)
      XCTAssertEqual(
        request.placement.heightRatio.bitPattern, Double.leastNonzeroMagnitude.bitPattern)
      XCTAssertEqual(request.inset.bitPattern, Double(0).bitPattern)
    }
  }

  func testEncodingTaggedPlacementAndMetadataKeepsCoordinatePrecision() throws {
    struct Placement: Decodable { let screen: Point }
    struct TaggedPlacement: Decodable { let value: Placement }
    struct Parameter: Decodable { let exampleInput: TaggedPlacement }

    let action = try ActionTestFixtures.windowAction(
      .windowPlacement,
      input:
        #"{"placement":{"kind":"fill"},"screen":{"kind":"point","x":-0.0,"y":1.2345678901234567}}"#
    )
    let input = try XCTUnwrap(action.rawInput)
    let parameter = try XCTUnwrap(
      ActionInputParameter(name: "window", description: "Window target.", exampleInput: input))
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let encodedInput = try decoder.decode(TaggedPlacement.self, from: encoder.encode(input))
    let encodedParameter = try decoder.decode(Parameter.self, from: encoder.encode(parameter))

    for placement in [encodedInput.value, encodedParameter.exampleInput.value] {
      XCTAssertEqual(placement.screen.kind, "point")
      XCTAssertEqual(placement.screen.x.bitPattern, Double(0).bitPattern)
      XCTAssertEqual(placement.screen.y.bitPattern, Double(1.2345678901234567).bitPattern)
    }
  }

  func testNestedCodecProjectsNativeErrorsAtTheCallerPath() {
    struct Container: Codable { let input: ActionInput }

    let malformedInputs = [
      #"{"shape":"string","value":" "}"#,
      #"{"shape":"window-move","value":{"direction":"previous","preservesRelativePosition":0}}"#,
    ]
    for input in malformedInputs {
      XCTAssertThrowsError(try ActionCodec.decodeInput(Data(input.utf8))) {
        guard case ActionCodecError.invalidData = $0 else {
          return XCTFail("Expected an invalid-data error from the Rust codec.")
        }
      }
      let data = Data(#"{"input":\#(input)}"#.utf8)
      XCTAssertThrowsError(try JSONDecoder().decode(Container.self, from: data)) {
        guard case DecodingError.dataCorrupted(let context) = $0 else {
          return XCTFail("Expected a data-corrupted error from the Rust codec.")
        }
        XCTAssertEqual(context.codingPath.map(\.stringValue), ["input"])
        XCTAssertTrue(context.underlyingError is ActionCodecError)
      }
    }
    XCTAssertThrowsError(try JSONEncoder().encode(Container(input: .string(" ")))) {
      guard case EncodingError.invalidValue(let value, let context) = $0 else {
        return XCTFail("Expected an invalid-value error from the Rust codec.")
      }
      XCTAssertEqual(value as? ActionInput, .string(" "))
      XCTAssertEqual(context.codingPath.map(\.stringValue), ["input"])
      XCTAssertTrue(context.underlyingError is ActionCodecError)
    }
  }
}
