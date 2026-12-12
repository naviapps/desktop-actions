import DesktopActions
import XCTest

final class ActionPermissionHintTests: XCTestCase {
  func testPermissionReasonsUseCanonicalRawAndCodableValues() throws {
    let values = [
      "accessibility",
      "accessibility-key-event",
      "accessibility-windowing",
      "automation-apple-events",
      "screen-recording-capture",
    ]
    XCTAssertEqual(ActionPermissionReason.allCases.map(\.rawValue), values)
    for (reason, value) in zip(ActionPermissionReason.allCases, values) {
      let data = try JSONEncoder().encode(reason)
      XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"\(value)\"")
      XCTAssertEqual(try JSONDecoder().decode(ActionPermissionReason.self, from: data), reason)
    }
  }

  func testPermissionHintRoundTripsWithCanonicalCodableShape() throws {
    let hint = ActionPermissionHint(
      permission: .screenRecording,
      reason: .screenRecordingCapture
    )
    let data = try JSONEncoder().encode(hint)
    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
    XCTAssertEqual(
      fields, ["permission": "screen-recording", "reason": "screen-recording-capture"])
    XCTAssertEqual(try JSONDecoder().decode(ActionPermissionHint.self, from: data), hint)
  }

  func testPermissionHintIsHashable() {
    let hints: Set<ActionPermissionHint> = [
      .init(permission: .accessibility, reason: .accessibilityKeyEvent),
      .init(permission: .accessibility, reason: .accessibilityKeyEvent),
      .init(permission: .accessibility, reason: .accessibilityWindowing),
    ]

    XCTAssertEqual(hints.count, 2)
  }

  func testPermissionHintRejectsUnknownFieldsOnDecode() throws {
    let data = """
      {
        "permission": "accessibility",
        "reason": "accessibility-windowing",
        "metadata": {}
      }
      """.data(using: .utf8)!

    XCTAssertThrowsError(
      try JSONDecoder().decode(ActionPermissionHint.self, from: data)
    ) { error in
      guard case DecodingError.dataCorrupted(let context) = error else {
        return XCTFail("Expected dataCorrupted, got \(error)")
      }
      XCTAssertEqual(context.codingPath.map(\.stringValue), ["metadata"])
    }
  }
}
