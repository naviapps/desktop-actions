@_spi(ValidatedNativeProjection) import DesktopActions
import XCTest

final class ActionCodecTests: XCTestCase {
  func testEncodeUsesVersionedEnvelopeShape() throws {
    let data = try ActionCodec.encode(.openURL("https://example.com"))
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let action = object?["action"] as? [String: Any]

    XCTAssertEqual(ActionCodec.currentVersion, 1)
    XCTAssertEqual(object?["version"] as? Int, ActionCodec.currentVersion)
    XCTAssertEqual(action?["kind"] as? String, "action.workspace.open-url")
    XCTAssertEqual(action?["input"] as? String, "https://example.com")
  }

  func testEncodeDecodeRoundTrip() throws {
    let action = ActionRequest.keyboardShortcut("cmd+shift+k")
    let data = try ActionCodec.encode(action)
    let decoded = try ActionCodec.decode(data)
    XCTAssertEqual(decoded, action)
  }

  func testProjectsNormalizedActionsNestedInAnEnvelope() throws {
    let text = "/tmp/e\u{0301}"
    let placement = try ActionTestFixtures.windowAction(
      .windowPlacement,
      input: """
        {
          "placement": {"kind": "fill"},
          "screen": {"kind": "display-identifier", "displayIdentifier": 18446744073709551615},
          "inset": 1.2345678901234567
        }
        """)
    let move = try ActionTestFixtures.windowAction(
      .windowMove, input: #"{"direction":"next","preservesRelativePosition":false}"#)
    let cases: [(original: ActionRequest, expected: ActionRequest)] = [
      (.copy, .copy),
      (.openFolder(" \(text) "), .openFolder(text)),
      (placement, placement),
      (move, move),
    ]

    for (original, expected) in cases {
      let canonical = try ActionCodec.encode(original)
      let projected = try JSONDecoder().decode(ProjectedEnvelope.self, from: canonical)
      XCTAssertEqual(projected.action, expected)
      XCTAssertEqual(projected.action, try ActionCodec.decode(canonical))
    }
  }

  func testBareWindowRequestsProjectRustDefaultsAndCoordinatePrecision() throws {
    struct Placement: Decodable {
      struct Kind: Decodable { let kind: String }
      struct Point: Decodable {
        let kind: String
        let x: Double
        let y: Double
      }
      let placement: Kind
      let screen: Point
      let area: String
      let inset: Double
    }

    let placement = Data(
      #"{"kind":"action.window.placement","input":{"placement":{"kind":"fill"},"screen":{"kind":"point","x":-0.0,"y":1.2345678901234567}}}"#
        .utf8)
    let action = try ActionCodec.decodeRequest(placement)
    guard case .window(let input) = action.rawInput else {
      return XCTFail("Expected a window placement input")
    }
    XCTAssertEqual(input.shape, .windowPlacement)
    let request = try input.decode(Placement.self)
    XCTAssertEqual(request.placement.kind, "fill")
    XCTAssertEqual(request.screen.kind, "point")
    XCTAssertEqual(request.area, "visible")
    XCTAssertEqual(request.inset, 0)
    XCTAssertEqual(request.screen.x.bitPattern, (-0.0 as Double).bitPattern)
    XCTAssertEqual(request.screen.y, 1.2345678901234567)

    let move = Data(#"{"kind":"action.window.move","input":{"direction":"previous"}}"#.utf8)
    let movement = try ActionCodec.decodeRequest(move)
    guard case .window(let moveInput) = movement.rawInput else {
      return XCTFail("Expected a window move input")
    }
    XCTAssertEqual(moveInput.shape, .windowMove)
    XCTAssertEqual(
      try moveInput.decode(WindowMoveFields.self),
      WindowMoveFields(direction: "previous", preservesRelativePosition: true))
    XCTAssertEqual(try JSONDecoder().decode(ActionRequest.self, from: move), movement)
  }

  func testOriginalWindowCodecsRejectMismatchedDuplicateAndUnknownFields() {
    let values = [
      #"{"placement":{"kind":"fill"}}"#,
      #"{"direction":"previous","direction":"next"}"#,
      #"{"direction":"previous","unknown":true}"#,
    ]
    for value in values {
      let request = #"{"kind":"action.window.move","input":\#(value)}"#
      let envelope = #"{"version":1,"action":\#(request)}"#
      let input = #"{"shape":"window-move","value":\#(value)}"#
      for (wire, validate) in [
        (request, { data in _ = try ActionCodec.decodeRequest(data) }),
        (envelope, { data in _ = try ActionCodec.decode(data) }),
        (input, { data in _ = try ActionCodec.decodeInput(data) }),
      ] as [(String, (Data) throws -> Void)] {
        XCTAssertThrowsError(try validate(Data(wire.utf8)), wire) { error in
          guard case ActionCodecError.invalidData = error else { return XCTFail("\(error)") }
        }
      }
    }
  }

  private struct ProjectedEnvelope: Decodable {
    let action: ActionRequest

    private enum CodingKeys: String, CodingKey { case action }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      action = try ActionCodec.projectNormalizedRequest(
        from: container.superDecoder(forKey: .action))
    }
  }

  func testOriginalWireCodecsRejectInvalidUTF8WithoutReplacingText() throws {
    let text = "日本語🙂\u{FFFD}"
    let input = #"{"shape":"string","value":"\#(text)"}"#
    let request = #"{"kind":"action.workspace.open-folder","input":"\#(text)"}"#
    let envelope = #"{"version":1,"action":\#(request)}"#
    XCTAssertEqual(try ActionCodec.decodeInput(Data(input.utf8)), .string(text))
    XCTAssertEqual(try ActionCodec.decodeRequest(Data(request.utf8)), .openFolder(text))
    XCTAssertEqual(try ActionCodec.decode(Data(envelope.utf8)), .openFolder(text))

    for (wire, validate) in [
      (input, { data in _ = try ActionCodec.decodeInput(data) }),
      (request, { data in _ = try ActionCodec.decodeRequest(data) }),
      (envelope, { data in _ = try ActionCodec.decode(data) }),
    ] as [(String, (Data) throws -> Void)] {
      let invalid = Data(wire.replacingOccurrences(of: text, with: "@").utf8).map {
        $0 == 0x40 ? UInt8(0xff) : $0
      }
      XCTAssertThrowsError(try validate(Data(invalid))) { error in
        guard case ActionCodecError.invalidData = error else { return XCTFail("\(error)") }
      }
    }
    for (wire, validate) in [
      (
        #"{"shape":"string","value":"a","value":"b"}"#,
        { data in
          _ = try ActionCodec.decodeInput(data)
        }
      ),
      (
        #"{"kind":"action.workspace.open-folder","input":"a","input":"b"}"#,
        { data in
          _ = try ActionCodec.decodeRequest(data)
        }
      ),
    ] as [(String, (Data) throws -> Void)] {
      XCTAssertThrowsError(try validate(Data(wire.utf8))) { error in
        guard case ActionCodecError.invalidData = error else { return XCTFail("\(error)") }
      }
    }
  }

  func testSelectAllAndFindAreDistinctFromExplicitPhysicalShortcuts() throws {
    let cases: [(request: ActionRequest, identifier: String, shortcut: String)] = [
      (.selectAll, "action.editing.select-all", "cmd+a"),
      (.findInApp, "action.editing.find-in-app", "cmd+f"),
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]

    for (request, identifier, shortcut) in cases {
      let logical = Data(#"{"action":{"kind":"\#(identifier)"},"version":1}"#.utf8)
      let physical = Data(
        #"{"action":{"input":"\#(shortcut)","kind":"action.keyboard.shortcut"},"version":1}"#.utf8)
      XCTAssertEqual(try ActionCodec.decode(logical), request)
      XCTAssertEqual(try ActionCodec.encode(request, encoder: encoder), logical)
      XCTAssertEqual(try ActionCodec.decode(physical), .keyboardShortcut(shortcut))
      XCTAssertEqual(
        try ActionCodec.encode(.keyboardShortcut(shortcut), encoder: encoder), physical)
    }
  }

  func testDecodeRejectsUnsupportedVersionWithoutReadingActionPayload() {
    let data = Data(
      """
      {"version":999}
      """.utf8
    )

    XCTAssertThrowsError(try ActionCodec.decode(data)) { error in
      XCTAssertEqual(error as? ActionCodecError, .unsupportedVersion(999))
    }
  }

  func testDecodeRejectsUnknownEnvelopeFields() {
    let data = Data(
      """
      {
        "version": 1,
        "action": {
          "kind": "action.editing.copy"
        },
        "metadata": {}
      }
      """.utf8
    )

    XCTAssertThrowsError(try ActionCodec.decode(data))
  }

  func testDecodeValidatesOriginalActionsAndUsesTheSuppliedDecoder() throws {
    let envelope = Data(
      #"{"version":1,"action":{"kind":"action.workspace.open-folder","input":"  /tmp/例  "}}"#.utf8)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    XCTAssertEqual(try ActionCodec.decode(envelope, decoder: decoder), .openFolder("/tmp/例"))

    decoder.keyDecodingStrategy = .custom { path in
      if path.count == 1, path[0].stringValue == "action" { return RenamedActionKey.action }
      return path.last!
    }
    XCTAssertThrowsError(try ActionCodec.decode(envelope, decoder: decoder)) { error in
      guard case DecodingError.dataCorrupted = error else { return XCTFail("\(error)") }
    }

    let duplicate = Data(
      #"{"version":1,"action":{"kind":"action.workspace.open-folder","input":"a","input":"b"}}"#
        .utf8)
    XCTAssertThrowsError(try ActionCodec.decode(duplicate)) { error in
      guard case ActionCodecError.invalidData = error else { return XCTFail("\(error)") }
    }
  }

  private enum RenamedActionKey: String, CodingKey {
    case action = "renamedAction"
  }

  func testActionCodecErrorDescribesUnsupportedVersion() {
    XCTAssertEqual(
      ActionCodecError.unsupportedVersion(999).localizedDescription,
      "Unsupported action envelope version: 999."
    )
  }

  func testActionCodecErrorIsHashable() {
    XCTAssertEqual(
      Set([
        ActionCodecError.unsupportedVersion(999),
        ActionCodecError.unsupportedVersion(999),
      ]).count,
      1
    )
  }
}
