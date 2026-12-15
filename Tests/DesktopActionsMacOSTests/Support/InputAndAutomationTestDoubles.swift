import DesktopActions
import DesktopActionsMacOS
import Foundation

final class TestKeyEventPoster: KeyEventPosting, @unchecked Sendable {
  private let lock = NSLock()
  private var events: [ActionKeyStroke] = []
  private var systemKeys: [UInt16] = []
  private var editing: [(letter: UInt16, shift: Bool)] = []
  private let result: Bool
  private let editingResult: ActionResult

  init(result: Bool = true, editingResult: ActionResult = .success) {
    self.result = result
    self.editingResult = editingResult
  }

  func postKeyStroke(_ stroke: ActionKeyStroke) -> ActionResult {
    lock.withLock {
      events.append(stroke)
    }
    return result ? .success : .failure(.internalError("Failed to post key stroke event"))
  }

  @MainActor
  func postEditingKey(letter: UInt16, shift: Bool) -> ActionResult {
    lock.withLock {
      editing.append((letter, shift))
    }
    return editingResult
  }

  var editingRequests: [(letter: UInt16, shift: Bool)] { lock.withLock { editing } }

  var postedEvents: [ActionKeyStroke] {
    lock.withLock {
      events
    }
  }

  func postSystemKey(_ code: UInt16) -> ActionResult {
    lock.withLock { systemKeys.append(code) }
    return result ? .success : .failure(.internalError("Failed to post system key event"))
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
