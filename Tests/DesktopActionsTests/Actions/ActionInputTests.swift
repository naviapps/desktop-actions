import DesktopActions
import XCTest

final class ActionInputTests: XCTestCase {
  func testInputShapeMatchesPayload() throws {
    let placement = try ActionTestFixtures.windowInput(
      .windowPlacement, value: ActionTestFixtures.gridPlacement)
    let move = try ActionTestFixtures.windowInput(.windowMove, value: #"{"direction":"next"}"#)

    XCTAssertEqual(ActionInput.string("value").shape, .string)
    XCTAssertEqual(placement.shape, .windowPlacement)
    XCTAssertEqual(move.shape, .windowMove)
  }

  func testTextInputEqualityAndHashingPreserveUTF8Identity() {
    let composed = "caf\u{00E9}"
    let decomposed = "cafe\u{0301}"
    let inputs: Set<ActionInput> = [.string(composed), .string(decomposed), .string(composed)]

    XCTAssertEqual(composed, decomposed)
    XCTAssertNotEqual(ActionInput.string(composed), ActionInput.string(decomposed))
    XCTAssertEqual(inputs.count, 2)
    XCTAssertTrue(inputs.contains(.string(decomposed)))
  }

  func testWindowInputsCompareByNormalizedValueAndKeepDistinctDisplayIdentifiers() throws {
    let original =
      #"{"placement":{"kind":"fill"},"screen":{"kind":"display-identifier","displayIdentifier":18446744073709551615}}"#
    let equivalent =
      #"{"inset":0,"screen":{"displayIdentifier":18446744073709551615,"kind":"display-identifier"},"placement":{"kind":"fill"},"area":"visible"}"#
    let adjacent = original.replacingOccurrences(
      of: "18446744073709551615", with: "18446744073709551614")
    let placement = try ActionTestFixtures.windowInput(.windowPlacement, value: original)
    let samePlacement = try ActionTestFixtures.windowInput(.windowPlacement, value: equivalent)
    let differentDisplay = try ActionTestFixtures.windowInput(.windowPlacement, value: adjacent)
    let move = try ActionTestFixtures.windowInput(.windowMove, value: #"{"direction":"next"}"#)

    XCTAssertEqual(placement, samePlacement)
    XCTAssertNotEqual(placement, differentDisplay)
    XCTAssertEqual(Set([placement, samePlacement, differentDisplay, move]).count, 3)
  }
}
