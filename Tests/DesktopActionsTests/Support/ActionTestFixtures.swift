import DesktopActions
import Synchronization
import XCTest

enum ActionTestFixtures {
  static let gridPlacement =
    #"{"placement":{"kind":"grid","columns":2,"rows":1,"column":0,"row":0,"columnSpan":1,"rowSpan":1}}"#

  static func windowAction(_ kind: ActionKind, input: String) throws -> ActionRequest {
    try ActionCodec.decodeRequest(Data(#"{"kind":"\#(kind.identifier)","input":\#(input)}"#.utf8))
  }

  static func windowInput(_ shape: ActionInputShape, value: String) throws -> ActionInput {
    try ActionCodec.decodeInput(Data(#"{"shape":"\#(shape.rawValue)","value":\#(value)}"#.utf8))
  }

  static func assertExecutionCapacityReleased(
    _ runner: ActionRunner, report: ActionExecutionReport,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    repeat {
      let outcome = await runner.run(.copy) { _ in report }
      if case .busy = outcome {
        await Task.yield()
        continue
      }
      XCTAssertEqual(outcome, .completed(report), file: file, line: line)
      return
    } while clock.now < deadline
    XCTFail("Worker did not acknowledge completion", file: file, line: line)
  }

  static var actionKindCases: [(action: ActionRequest, kind: ActionKind)] {
    get throws {
      let cases =
        try inputFreeActionKindCases
        + inputActionCases.map { (action: $0.action, kind: $0.kind) }
      let actionsByKind = Dictionary(uniqueKeysWithValues: cases.map { ($0.kind, $0.action) })

      return ActionKind.allCases.compactMap { kind in
        actionsByKind[kind].map { action in (action: action, kind: kind) }
      }
    }
  }

  static var inputActionCases: [(kind: ActionKind, input: ActionInput, action: ActionRequest)] {
    get throws {
      let move = #"{"direction":"next"}"#

      return try [
        (.keyboardShortcut, .string("cmd+c"), .keyboardShortcut("cmd+c")),
        (.openURL, .string("https://example.com"), .openURL("https://example.com")),
        (.launchApplication, .string("com.example.App"), .launchApplication("com.example.App")),
        (.runShortcut, .string("Daily"), .runShortcut("Daily")),
        (.openFolder, .string("/Applications"), .openFolder("/Applications")),
        (
          .windowPlacement,
          windowInput(.windowPlacement, value: gridPlacement),
          windowAction(.windowPlacement, input: gridPlacement)
        ),
        (
          .windowMove,
          windowInput(.windowMove, value: move),
          windowAction(.windowMove, input: move)
        ),
      ]
    }
  }

  private static var inputFreeActionKindCases: [(action: ActionRequest, kind: ActionKind)] {
    [
      (.copy, .copy),
      (.paste, .paste),
      (.cut, .cut),
      (.undo, .undo),
      (.redo, .redo),
      (.selectAll, .selectAll),
      (.findInApp, .findInApp),
      (.hideFrontmostApplication, .hideFrontmostApplication),
      (.quitFrontmostApplication, .quitFrontmostApplication),
      (.volumeUp, .volumeUp),
      (.volumeDown, .volumeDown),
      (.toggleAudioMute, .toggleAudioMute),
      (.mediaPlayPause, .mediaPlayPause),
      (.mediaNext, .mediaNext),
      (.mediaPrevious, .mediaPrevious),
      (.showWindowOverview, .showWindowOverview),
      (.showDesktop, .showDesktop),
      (.lockScreen, .lockScreen),
      (.sleepSystem, .sleepSystem),
      (.switchToNextVirtualDesktop, .switchToNextVirtualDesktop),
      (.switchToPreviousVirtualDesktop, .switchToPreviousVirtualDesktop),
      (.missionControlAppExpose, .missionControlAppExpose),
      (.brightnessUp, .brightnessUp),
      (.brightnessDown, .brightnessDown),
      (.toggleAppearance, .toggleAppearance),
      (.showNotificationCenter, .showNotificationCenter),
      (.captureScreenFull, .captureScreenFull),
      (.captureScreenSelection, .captureScreenSelection),
      (.captureScreenWindow, .captureScreenWindow),
      (.minimizeFocusedWindow, .minimizeFocusedWindow),
      (.toggleFocusedWindowFullScreen, .toggleFocusedWindowFullScreen),
      (.closeForegroundWindow, .closeForegroundWindow),
    ]
  }
}

struct WindowMoveFields: Decodable, Equatable {
  let direction: String
  let preservesRelativePosition: Bool
}

final class ActionTestClock: Clock {
  typealias Instant = ContinuousClock.Instant

  private struct State {
    var elapsed: Duration = .zero
    var sleepers: [UUID: (deadline: Instant, signal: AsyncStream<Void>.Continuation)] = [:]
  }

  private let origin = ContinuousClock.now
  private let state = Mutex(State())
  private let onSleep: @Sendable () -> Void

  init(onSleep: @escaping @Sendable () -> Void = {}) { self.onSleep = onSleep }

  var minimumResolution: Duration { .nanoseconds(1) }
  var now: Instant { state.withLock { origin.advanced(by: $0.elapsed) } }

  func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
    try Task.checkCancellation()
    let (waiting, signal) = AsyncStream<Void>.makeStream()
    let id = UUID()
    let registered = state.withLock { state in
      guard origin.advanced(by: state.elapsed) < deadline else { return false }
      state.sleepers[id] = (deadline, signal)
      return true
    }
    guard registered else { return }
    defer { state.withLock { _ = $0.sleepers.removeValue(forKey: id) } }
    onSleep()
    var waiter = waiting.makeAsyncIterator()
    _ = await waiter.next()
    try Task.checkCancellation()
  }

  func advance(by duration: Duration) {
    let ready = state.withLock { state in
      state.elapsed += duration
      let deadline = origin.advanced(by: state.elapsed)
      return state.sleepers.values.filter { $0.deadline <= deadline }.map(\.signal)
    }
    for signal in ready { signal.finish() }
  }
}
