import DesktopActions
import WindowManagement
import XCTest

final class ActionInputCodingTests: XCTestCase {
  func testTypedInputsProjectCanonicalNativeValuesAfterRoundtrip() throws {
    let cases: [(input: ActionInput, expected: ActionInput)] = [
      (.string(" \thttps://example.com \n"), .string("https://example.com")),
      (
        .windowPlacement(.init(placement: .fill, display: .displayIdentifier(.max))),
        .windowPlacement(.init(placement: .fill, display: .displayIdentifier(.max)))
      ),
      (
        .windowMove(.init(direction: .previous, preservesRelativePosition: false)),
        .windowMove(.init(direction: .previous, preservesRelativePosition: false))
      ),
    ]
    for (input, expected) in cases {
      let encoded = try JSONEncoder().encode(input)
      XCTAssertEqual(try ActionCodec.decodeInput(encoded), expected)
      let decoded = try JSONDecoder().decode(ActionInput.self, from: encoded)
      XCTAssertEqual(decoded, expected)
    }
  }

  func testTaggedWindowInputsProjectRustDefaults() throws {
    let placement = Data(
      #"{"shape":"window-placement","value":{"placement":{"kind":"fill"}}}"#.utf8)
    let move = Data(#"{"shape":"window-move","value":{"direction":"previous"}}"#.utf8)
    let cases: [(wire: Data, expected: ActionInput)] = [
      (placement, .windowPlacement(.init(placement: .fill))),
      (move, .windowMove(.init(direction: .previous))),
    ]
    for (wire, expected) in cases {
      XCTAssertEqual(try ActionCodec.decodeInput(wire), expected)
      XCTAssertEqual(try JSONDecoder().decode(ActionInput.self, from: wire), expected)
    }
  }

  func testTaggedInputPreservesRustTextAndWindowProjection() throws {
    let text = "e\u{0301} 日本語🙂\u{200B}"
    let string = Data(#"{"shape":"string","value":"  \#(text)  "}"#.utf8)
    XCTAssertEqual(try ActionCodec.decodeInput(string), .string(text))
    XCTAssertEqual(try JSONDecoder().decode(ActionInput.self, from: string), .string(text))

    let placement = Data(
      #"{"shape":"window-placement","value":{"placement":{"kind":"fill"},"screen":{"kind":"point","x":-0.0,"y":1.2345678901234567}}}"#
        .utf8)
    for input in [
      try ActionCodec.decodeInput(placement),
      try JSONDecoder().decode(ActionInput.self, from: placement),
    ] {
      guard case .windowPlacement(let request) = input, case .point(let point) = request.display
      else { return XCTFail("Expected a placement with a point display target") }
      XCTAssertEqual(point.x, 0)
      XCTAssertEqual(point.x.sign, .plus)
      XCTAssertEqual(point.y, 1.2345678901234567)
    }
  }

  func testEncodingTaggedPlacementAndMetadataKeepsCoordinatePrecision() throws {
    struct TaggedPlacement: Decodable { let value: WindowPlacementRequest }
    struct Parameter: Decodable { let exampleInput: TaggedPlacement }

    let request = WindowPlacementRequest(
      placement: .fill, display: .point(.init(x: -0.0, y: 1.2345678901234567)))
    let input = ActionInput.windowPlacement(request)
    let parameter = try XCTUnwrap(
      ActionInputParameter(name: "window", description: "Window target.", exampleInput: input))
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let encodedInput = try decoder.decode(TaggedPlacement.self, from: encoder.encode(input))
    let encodedParameter = try decoder.decode(Parameter.self, from: encoder.encode(parameter))

    for placement in [encodedInput.value, encodedParameter.exampleInput.value] {
      guard case .point(let point) = placement.display else {
        return XCTFail("Expected a placement with a point display target")
      }
      XCTAssertEqual(Double(point.x).bitPattern, Double(0).bitPattern)
      XCTAssertEqual(Double(point.y).bitPattern, Double(1.2345678901234567).bitPattern)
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
