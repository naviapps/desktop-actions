import DesktopActions
import XCTest

final class ActionPermissionTests: XCTestCase {
  func testPermissionUsesCanonicalRawAndCodableValues() throws {
    let values = ["accessibility", "automation", "screen-recording"]
    XCTAssertEqual(ActionPermission.allCases.map(\.rawValue), values)
    for (permission, value) in zip(ActionPermission.allCases, values) {
      let data = try JSONEncoder().encode(permission)
      XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"\(value)\"")
      XCTAssertEqual(try JSONDecoder().decode(ActionPermission.self, from: data), permission)
    }
  }
}
