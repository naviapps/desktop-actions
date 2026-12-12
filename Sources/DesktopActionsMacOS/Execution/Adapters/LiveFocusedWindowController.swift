import DesktopActions
import WindowManagementMacOS

struct LiveFocusedWindowController: FocusedWindowControlling {
  private let performNative: @MainActor @Sendable (WindowingExecution) throws -> ActionResult

  init(
    performNative: @escaping @MainActor @Sendable (WindowingExecution) throws -> ActionResult =
      Self.performSystemOperation
  ) {
    self.performNative = performNative
  }

  @MainActor
  func perform(_ execution: WindowingExecution) throws(FocusedWindowControlError) -> ActionResult {
    guard !Task.isCancelled else { return .success }
    do {
      return try performNative(execution)
    } catch let error as WindowAccessibilityError {
      throw FocusedWindowControlError(error)
    } catch {
      throw .unexpected(String(describing: error))
    }
  }

  @MainActor
  private static func performSystemOperation(_ execution: WindowingExecution) throws -> ActionResult
  {
    switch execution {
    case .closeForegroundWindow:
      try AXWindowController().requestClose(.focused)
    case .minimizeFocusedWindow:
      try AXWindowController().setMinimized(.focused, isMinimized: true)
    case .toggleFocusedWindowFullScreen:
      try AXWindowController().toggleFullScreen(.focused)
    case .placeFocusedWindow, .moveFocusedWindow:
      return try execution.performNativeFocusedPlacement()
    }
    return .success
  }
}
