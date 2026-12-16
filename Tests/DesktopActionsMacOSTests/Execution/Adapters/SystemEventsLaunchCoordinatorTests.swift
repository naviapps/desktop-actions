import AppKit
import Darwin
import DesktopActions
import Foundation
import XCTest

@testable import DesktopActionsMacOS

final class SystemEventsLaunchCoordinatorTests: XCTestCase {
  func testIndependentDefaultExecutorsShareLiveSystemEventsPreparation() async throws {
    let first = ActionExecutor()
    let second = ActionExecutor()
    let firstLauncher = await first.selectedLiveSystemEventsLauncher()
    let secondLauncher = await second.selectedLiveSystemEventsLauncher()

    XCTAssertTrue(
      try XCTUnwrap(firstLauncher) === XCTUnwrap(secondLauncher),
      "Independent default executors must use the same live System Events launcher"
    )
  }

  @MainActor
  func testOwnedNaturalColdSystemEventsLaunchDoesNotActivateIt() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let lease = environment["NAVI_DESKTOP_ACTIONS_OWNED_SYSTEM_EVENTS"] else {
      throw XCTSkip("Owned native System Events probe not selected")
    }
    let selectionPath = try XCTUnwrap(environment["VM_RUNNER_SOURCE_FILES"])
    let selection = URL(fileURLWithPath: selectionPath).resolvingSymlinksInPath()
    let source = selection.deletingLastPathComponent()
    let workspace = source.deletingLastPathComponent()
    guard selection.lastPathComponent == ".vm-runner-source-files.json",
      source.lastPathComponent == "source",
      workspace.deletingLastPathComponent().path
        == URL(fileURLWithPath: "/tmp")
        .resolvingSymlinksInPath().path
    else { return XCTFail("The native probe requires a captured lease workspace") }
    let marker = try JSONDecoder().decode(
      [String: String].self, from: Data(contentsOf: workspace.appendingPathComponent("lease.json")))
    guard UUID(uuidString: lease) != nil, workspace.lastPathComponent == "workspace-" + lease,
      marker == ["lease": lease], getuid() != 0, getuid() == geteuid()
    else { return XCTFail("The native probe requires its owned non-root lease") }

    let machine = Process()
    let output = Pipe()
    machine.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
    machine.arguments = ["-n", "hw.model"]
    machine.standardOutput = output
    try machine.run()
    machine.waitUntilExit()
    let model = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard machine.terminationStatus == 0, model.hasPrefix("VirtualMac") else {
      return XCTFail("The native probe requires a virtual Mac")
    }

    let bundle = "com.apple.systemevents"
    func running() -> Bool {
      NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        .contains { !$0.isTerminated }
    }
    if running() {
      print("DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_ALREADY_RUNNING")
      throw XCTSkip("System Events was already running; a cold start was not forced")
    }
    guard NSWorkspace.shared.frontmostApplication != nil else {
      print("DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_NO_FOREGROUND")
      throw XCTSkip("A graphical foreground application is unavailable")
    }
    let first = ActionExecutor()
    let second = ActionExecutor()
    let firstSelection = await first.selectedLiveSystemEventsLauncher()
    let secondSelection = await second.selectedLiveSystemEventsLauncher()
    let firstLauncher = try XCTUnwrap(firstSelection)
    let secondLauncher = try XCTUnwrap(secondSelection)
    // Exercise only launch preparation; no AppleScript, permission prompt or global input.
    let results = await withTaskGroup(of: Bool?.self, returning: [Bool].self) { group in
      group.addTask { await firstLauncher.ensureRunning() }
      group.addTask { await secondLauncher.ensureRunning() }
      group.addTask {
        try? await Task.sleep(for: .seconds(8))
        return nil
      }
      var results: [Bool] = []
      for await result in group {
        guard let result else { break }
        results.append(result)
        if results.count == 2 { break }
      }
      group.cancelAll()
      return results
    }
    XCTAssertEqual(results, [true, true])
    XCTAssertTrue(running())
    let foreground = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
    XCTAssertNotEqual(foreground.bundleIdentifier, bundle)
    print("DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_COLD_START_CHECKED")
  }
}

extension ActionExecutor {
  fileprivate func selectedLiveSystemEventsLauncher() -> LiveSystemEventsLauncher? {
    dependencies.systemEventsLauncher as? LiveSystemEventsLauncher
  }
}
