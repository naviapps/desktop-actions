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
  private let closeError: FocusedWindowControlError?
  private let minimizeError: FocusedWindowControlError?
  private let toggleFullScreenError: FocusedWindowControlError?
  private let placeError: FocusedWindowControlError?
  private let moveError: FocusedWindowControlError?

  init(
    closeError: FocusedWindowControlError? = nil,
    placeError: FocusedWindowControlError? = nil,
    moveError: FocusedWindowControlError? = nil,
    minimizeError: FocusedWindowControlError? = nil,
    toggleFullScreenError: FocusedWindowControlError? = nil
  ) {
    self.closeError = closeError
    self.placeError = placeError
    self.moveError = moveError
    self.minimizeError = minimizeError
    self.toggleFullScreenError = toggleFullScreenError
  }

  @MainActor
  func perform(_ execution: WindowingExecution) throws(FocusedWindowControlError) -> ActionResult {
    switch execution {
    case .closeForegroundWindow:
      if let closeError { throw closeError }
      lock.withLock { closeCalls += 1 }
    case .minimizeFocusedWindow:
      if let minimizeError { throw minimizeError }
      lock.withLock { minimizeCalls += 1 }
    case .toggleFocusedWindowFullScreen:
      lock.withLock { toggleFullScreenCalls += 1 }
      if let toggleFullScreenError { throw toggleFullScreenError }
    case .placeFocusedWindow(let request):
      if let placeError { throw placeError }
      lock.withLock { placement = request }
    case .moveFocusedWindow(let request):
      if let moveError { throw moveError }
      lock.withLock { move = request }
    }
    return .success
  }

  var recordedCloseCalls: Int { lock.withLock { closeCalls } }
  var recordedMinimizeCalls: Int { lock.withLock { minimizeCalls } }
  var recordedToggleFullScreenCalls: Int { lock.withLock { toggleFullScreenCalls } }
  var recordedPlacement: WindowPlacementRequest? { lock.withLock { placement } }
  var recordedMove: WindowMoveRequest? { lock.withLock { move } }
}
