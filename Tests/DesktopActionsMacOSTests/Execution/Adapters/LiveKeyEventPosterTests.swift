import ApplicationServices
import XCTest

@testable import DesktopActionsMacOS

final class LiveKeyEventPosterTests: XCTestCase {
  @MainActor
  func testNativeLayoutCheckRunsSynchronouslyOnTheCallerAndCanRefusePosting() {
    var checks = 0
    let posted = LiveKeyEventPoster().postKeyStroke(virtualKey: 12, flags: .maskCommand) {
      XCTAssertTrue(Thread.isMainThread)
      checks += 1
      return false
    }
    XCTAssertFalse(posted)
    XCTAssertEqual(checks, 1)
  }

  @MainActor
  func testNativePostingSkipsALayoutCheckAfterCallerCancellation() async {
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      let poster = LiveKeyEventPoster()
      let posted = poster.postKeyStroke(virtualKey: 12, flags: .maskCommand) {
        XCTFail("A cancelled caller must not recheck the keyboard layout.")
        return false
      }
      XCTAssertFalse(posted)
    }
    await task.value
  }
}
