import DesktopActions
import DesktopActionsMacOS
import Foundation
import WindowManagement

final class TestFocusedWindowController: FocusedWindowControlling, @unchecked Sendable {
  private let lock = NSLock()
  private var placement: WindowPlacementRequest?
  private var move: WindowMoveRequest?
  private var minimizeCalls = 0
  private var toggleFullScreenCalls = 0
  private var closeCalls = 0
  private let result: ActionResult

  init(result: ActionResult = .success) {
    self.result = result
  }

  @MainActor
  func perform(
    _ execution: WindowingExecution, dispatch _: @MainActor @Sendable () -> ActionResult
  ) -> ActionResult {
    lock.withLock {
      switch execution {
      case .closeForegroundWindow: closeCalls += 1
      case .minimizeFocusedWindow: minimizeCalls += 1
      case .toggleFocusedWindowFullScreen: toggleFullScreenCalls += 1
      case .placeFocusedWindow(let request): placement = request
      case .moveFocusedWindow(let request): move = request
      }
    }
    return result
  }

  var recordedCloseCalls: Int { lock.withLock { closeCalls } }
  var recordedMinimizeCalls: Int { lock.withLock { minimizeCalls } }
  var recordedToggleFullScreenCalls: Int { lock.withLock { toggleFullScreenCalls } }
  var recordedPlacement: WindowPlacementRequest? { lock.withLock { placement } }
  var recordedMove: WindowMoveRequest? { lock.withLock { move } }
}
