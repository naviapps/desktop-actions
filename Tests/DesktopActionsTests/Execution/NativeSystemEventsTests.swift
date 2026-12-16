import Synchronization
import XCTest

@testable import DesktopActions

@MainActor
final class NativeSystemEventsTests: XCTestCase {
  func testWorkerCompletionDeliversReadiness() async {
    let running = await NativeSystemEvents.waitForReadiness(
      begin: { context, complete, release in
        let address = UInt(bitPattern: context)
        Task.detached {
          let context = UnsafeMutableRawPointer(bitPattern: address)
          complete(context, 1)
          release(context)
        }
        return 1
      },
      cancel: { _ in XCTFail("The Swift task did not cancel") }
    )

    XCTAssertTrue(running)
  }

  func testRejectionReturnsFalseWithoutACompletion() async {
    let running = await NativeSystemEvents.waitForReadiness(
      begin: { context, _, release in
        release(context)
        return 0
      },
      cancel: { _ in XCTFail("An invalid waiter cannot be cancelled") }
    )

    XCTAssertFalse(running)
  }

  func testCancellationBeforeRegistrationForwardsTheWaiterAndWinsOverCompletion() async {
    let cancellations = Mutex<[UInt64]>([])
    let task = Task {
      await NativeSystemEvents.waitForReadiness(
        begin: { context, complete, release in
          withUnsafeCurrentTask { $0?.cancel() }
          complete(context, 1)
          release(context)
          return 42
        },
        cancel: { waiter in cancellations.withLock { $0.append(waiter) } }
      )
    }

    let running = await task.value
    XCTAssertFalse(running)
    XCTAssertEqual(cancellations.withLock { $0 }, [42])
  }

  func testCancellationAfterRegistrationForwardsTheWaiter() async throws {
    let cancellations = Mutex<[UInt64]>([])
    var completeCancellation: (() -> Void)?
    let task = Task.immediate {
      await NativeSystemEvents.waitForReadiness(
        begin: { context, complete, release in
          completeCancellation = {
            complete(context, 0)
            release(context)
          }
          return 42
        },
        cancel: { waiter in cancellations.withLock { $0.append(waiter) } }
      )
    }

    task.cancel()
    XCTAssertEqual(cancellations.withLock { $0 }, [42])
    try XCTUnwrap(completeCancellation)()
    let running = await task.value
    XCTAssertFalse(running)
  }
}
