import XCTest

@testable import DesktopActions

final class ApplicationLaunchRequestTests: XCTestCase {
  @MainActor
  func testNativeApplicationLaunchCompletionCanResumeFromAWorker() async throws {
    let request = ApplicationLaunchRequest<ActionExecutionContext.NativeOutcome>()
    let outcome = await withCheckedContinuation { continuation in
      precondition(request.begin(continuation))
      Task.detached {
        let complete:
          @convention(c) (
            UnsafeMutableRawPointer?, UInt32, UnsafePointer<UInt8>?, Int
          ) -> Void = completeApplicationLaunch
        let release: @convention(c) (UnsafeMutableRawPointer?) -> Void = releaseApplicationLaunch
        let context = Unmanaged.passRetained(request).toOpaque()
        let bytes = Array("Application path must point to an .app bundle".utf8)
        bytes.withUnsafeBufferPointer { complete(context, 1, $0.baseAddress, $0.count) }
        complete(context, 0, nil, 0)
        release(context)
      }
    }
    let result = try XCTUnwrap(outcome)
    XCTAssertNil(result.result)
    XCTAssertEqual(result.diagnostic?.isWarning, true)
    XCTAssertEqual(result.diagnostic?.message, "Application path must point to an .app bundle")
  }

  func testCancellationWinsBeforeACompletionArrives() async {
    let request = ApplicationLaunchRequest<ActionExecutionContext.NativeOutcome>()
    let outcome = await withCheckedContinuation { continuation in
      precondition(request.begin(continuation))
      request.finish(nil)
      request.finish((.success, nil))
    }
    XCTAssertNil(outcome)
  }
}
