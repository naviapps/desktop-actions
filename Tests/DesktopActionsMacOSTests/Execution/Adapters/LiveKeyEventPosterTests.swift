import XCTest

@testable import DesktopActionsMacOS

final class LiveKeyEventPosterTests: XCTestCase {
  @MainActor
  func testNativeEditingRefusesPostingAfterCallerCancellation() async {
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      let outcome = LiveKeyEventPoster().postEditingKey(letter: 0x7A, shift: false)
      guard case .postingFailed = outcome else {
        return XCTFail("A cancelled caller must not post an editing key.")
      }
    }
    await task.value
  }
}
