import DesktopActions
import WindowManagementMacOS

struct LiveFocusedWindowController: FocusedWindowControlling {
  private let performNative: @MainActor @Sendable (WindowingExecution) throws -> Void

  init(
    performNative: @escaping @MainActor @Sendable (WindowingExecution) throws -> Void =
      Self.performSystemOperation
  ) {
    self.performNative = performNative
  }

  @MainActor
  func perform(_ execution: WindowingExecution) throws(FocusedWindowControlError) {
    guard !Task.isCancelled else { return }
    do {
      try performNative(execution)
    } catch let error as WindowAccessibilityError {
      throw FocusedWindowControlError(error)
    } catch let error as WindowPlacerError {
      throw FocusedWindowControlError(error)
    } catch {
      throw .unexpected(String(describing: error))
    }
  }

  @MainActor
  private static func performSystemOperation(_ execution: WindowingExecution) throws {
    switch execution {
    case .closeForegroundWindow:
      try AXWindowController().requestClose(.focused)
    case .minimizeFocusedWindow:
      try AXWindowController().setMinimized(.focused, isMinimized: true)
    case .toggleFocusedWindowFullScreen:
      try AXWindowController().toggleFullScreen(.focused)
    case .placeFocusedWindow(let request):
      try WindowPlacer().place(request, for: .focused, displayFallback: .none)
    case .moveFocusedWindow(let request):
      try WindowPlacer().moveToAdjacentDisplay(request, for: .focused, displayFallback: .none)
    }
  }
}
