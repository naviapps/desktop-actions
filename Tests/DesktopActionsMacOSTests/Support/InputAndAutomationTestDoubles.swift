import ApplicationServices
import DesktopActions
import DesktopActionsMacOS
import Foundation

final class TestKeyEventPoster: KeyEventPosting, @unchecked Sendable {
  private let lock = NSLock()
  private var events: [(virtualKey: CGKeyCode, flags: CGEventFlags)] = []
  private var systemKeys: [UInt16] = []
  private var editing: [(letter: UInt16, shift: Bool)] = []
  private let result: Bool
  private let editingOutcome: MacOSKeyEvents.EditingOutcome

  init(result: Bool = true, editingOutcome: MacOSKeyEvents.EditingOutcome = .posted) {
    self.result = result
    self.editingOutcome = editingOutcome
  }

  func postKeyStroke(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool {
    lock.withLock {
      events.append((virtualKey, flags))
    }
    return result
  }

  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> MacOSKeyEvents.EditingOutcome {
    lock.withLock {
      editing.append((letter, shift))
    }
    return editingOutcome
  }

  var editingRequests: [(letter: UInt16, shift: Bool)] { lock.withLock { editing } }

  var postedEvents: [(virtualKey: CGKeyCode, flags: CGEventFlags)] {
    lock.withLock {
      events
    }
  }

  func postSystemKey(_ code: UInt16) -> Bool {
    lock.withLock { systemKeys.append(code) }
    return result
  }

  var postedSystemKeys: [UInt16] { lock.withLock { systemKeys } }
}

struct TestAppleScriptExecutor: AppleScriptExecuting {
  let result: Result<Void, AppleScriptExecutionFailure>

  init(result: Result<Void, AppleScriptExecutionFailure> = .success(())) {
    self.result = result
  }

  func execute(source _: String) async -> Result<Void, AppleScriptExecutionFailure> {
    result
  }
}

actor TestSystemEventsLauncher: SystemEventsLaunching {
  private var count = 0
  private let result: Bool

  init(result: Bool = true) {
    self.result = result
  }

  func ensureRunning() async -> Bool {
    count += 1
    return result
  }

  var invocationCount: Int {
    count
  }
}

final class TestScreenCaptureProcessRunner: ScreenCaptureProcessRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var arguments: [[String]] = []
  private let result: Result<Void, ScreenCaptureProcessFailure>

  init(result: Result<Void, ScreenCaptureProcessFailure> = .success(())) {
    self.result = result
  }

  func run(arguments: [String]) async throws {
    lock.withLock {
      self.arguments.append(arguments)
    }
    try result.get()
  }

  var receivedArguments: [[String]] {
    lock.withLock {
      arguments
    }
  }
}

struct TestScreenCaptureAccessChecker: ScreenCaptureAccessChecking {
  let result: Bool

  init(result: Bool = true) {
    self.result = result
  }

  func hasAccess() -> Bool {
    result
  }
}
