import Darwin
import DesktopActions
import DesktopActionsMacOS
import Foundation
import XCTest

final class NativeAppleScriptStepTests: XCTestCase {
  func testOwnedScriptRunsWithoutOpeningApplicationsOrPostingInput() async throws {
    let report = try await ActionExecutor().execute(
      plan: ActionPlan(steps: [ownedAppleScriptStep("return 1 + 1")]))
    XCTAssertEqual(report.finalResult, .success)
  }

  func testNativeErrorNumberSurvivesWithoutExposingScriptOrErrorText() async throws {
    let secret = "owned-sensitive-marker-" + UUID().uuidString
    let cases: [(Int, ActionErrorCode, ActionPermission?)] = [
      (-1743, .permissionDenied, .automation),
      (-600, .appleScriptFailed, nil),
      (42, .appleScriptFailed, nil),
    ]
    for (number, code, permission) in cases {
      let recovery = AutomationDeniedRecorder()
      let log = LogRecorder()
      let executor = ActionExecutor(
        configuration: .init(
          permissions: .init(onAutomationDenied: recovery.record),
          log: { level, message in
            XCTAssertFalse(message.contains(secret))
            log.record(level, message)
          }))
      let report = try await executor.execute(
        plan: ActionPlan(steps: [ownedAppleScriptStep("error \"\(secret)\" number \(number)")]))
      guard case .failure(let error) = report.finalResult else {
        return XCTFail("Expected script failure")
      }
      XCTAssertEqual(error.code, code)
      XCTAssertEqual(error.permission, permission)
      XCTAssertEqual(error.appleScriptErrorNumber, number)
      XCTAssertFalse(error.diagnosticMessage.contains(secret))
      XCTAssertTrue(log.contains(level: .error, message: error.diagnosticMessage))
      let recoveryNumber = await recovery.appleScriptErrorNumber
      XCTAssertEqual(recoveryNumber, permission == .automation ? number : nil)
    }
  }

  func testCancellationStopsAndReapsOnlyTheOwnedScriptBeforeReturning() async throws {
    let marker = "navi-owned-script-" + UUID().uuidString
    let plan = ActionPlan(steps: [
      ownedAppleScriptStep("set ownedMarker to \"\(marker)\"\ndelay 30")
    ])
    let diagnostics = InvocationRecorder()
    let executor = ActionExecutor(configuration: .init(log: { _, _ in diagnostics.record() }))
    let task = Task {
      try await executor.execute(plan: plan)
    }
    defer { task.cancel() }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(3))
    var pid: pid_t?
    while clock.now < deadline {
      pid = try process(matching: marker)
      if pid != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard let pid else {
      task.cancel()
      _ = await task.result
      return XCTFail("Owned script never started")
    }
    let start = clock.now
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch is CancellationError {}
    XCTAssertEqual(diagnostics.invocationCount, 0)
    XCTAssertLessThan(start.duration(to: clock.now), .seconds(2))
    let status = kill(pid, 0)
    let nativeError = errno
    XCTAssertEqual(status, -1)
    XCTAssertEqual(nativeError, ESRCH)
    XCTAssertNil(try process(matching: marker))
  }

  private func process(matching marker: String) throws -> pid_t? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", marker]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus == 1 { return nil }
    guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
    let values = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    guard values.count == 1, let pid = pid_t(values[0]) else {
      throw CocoaError(.executableRuntimeMismatch)
    }
    return pid
  }
}
