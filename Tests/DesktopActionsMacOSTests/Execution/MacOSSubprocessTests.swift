import Darwin
import DesktopActions
import Foundation
import XCTest

@MainActor
final class MacOSSubprocessTests: XCTestCase {
  func testArgumentsAndExitStatusArePreservedWithoutCapturingTheScreen() async throws {
    let fixture = try makeTemporaryExecutable(
      "[ \"$1\" = '-i' ] && [ \"$2\" = '-W' ] && exit 0\nexit 2")
    let success = try await MacOSSubprocess.run(executable: fixture, arguments: ["-i", "-W"])
    XCTAssertTrue(success.succeeded)
    let failure = try await MacOSSubprocess.run(executable: fixture, arguments: ["unexpected"])
    guard case .exited(let status) = failure.termination else {
      return XCTFail("Expected a normal exit")
    }
    XCTAssertEqual(status, 2)
  }

  func testCancellationStopsAndReapsTheOwnedChildIgnoringTerminate() async throws {
    let directory = try makeTemporaryDirectory()
    let ready = directory.appendingPathComponent("ready")
    let fixture = try makeTemporaryExecutable(
      "trap '' TERM\necho $$ > '\(ready.path)'\nexec /bin/sleep 5", in: directory)
    let task = Task { try await MacOSSubprocess.run(executable: fixture, arguments: []) }
    defer { task.cancel() }
    guard let pid = try await waitForFixturePID(at: ready) else {
      task.cancel()
      _ = await task.result
      return XCTFail("Owned capture fixture did not publish its PID")
    }
    let cancelledAt = ContinuousClock.now
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Cancelled capture must not succeed")
    } catch is CancellationError {
      XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(3))
      let status = Darwin.kill(pid, 0)
      let nativeError = errno
      XCTAssertEqual(status, -1)
      XCTAssertEqual(nativeError, ESRCH)
    }
  }

  func testCancellationBeforeLaunchDoesNotStartTheExecutable() async throws {
    let directory = try makeTemporaryDirectory()
    let marker = directory.appendingPathComponent("started")
    let fixture = try makeTemporaryExecutable("touch '\(marker.path)'", in: directory)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await MacOSSubprocess.run(executable: fixture, arguments: [])
    }
    do {
      _ = try await task.value
      XCTFail("A cancelled capture must throw")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
  }
}
