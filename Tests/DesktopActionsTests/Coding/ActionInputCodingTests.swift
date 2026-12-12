import DesktopActions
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
      let decoded = try JSONDecoder().decode(ActionInput.self, from: encoded)
      XCTAssertEqual(decoded, expected)
    }
  }

  func testNestedCodecProjectsNativeErrorsAtTheCallerPath() {
    struct Container: Codable { let input: ActionInput }

    let data = Data(#"{"input":{"shape":"string","value":" "}}"#.utf8)
    XCTAssertThrowsError(try JSONDecoder().decode(Container.self, from: data)) {
      guard case DecodingError.dataCorrupted(let context) = $0 else {
        return XCTFail("Expected a data-corrupted error from the Rust codec.")
      }
      XCTAssertEqual(context.codingPath.map(\.stringValue), ["input"])
      XCTAssertTrue(context.underlyingError is ActionCodecError)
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
