import DesktopActions

struct LiveFocusedWindowController: FocusedWindowControlling {
  private let performNative: @MainActor @Sendable (WindowingExecution) -> ActionResult

  init(
    performNative: @escaping @MainActor @Sendable (WindowingExecution) -> ActionResult = {
      $0.performNativeFocusedWindow()
    }
  ) {
    self.performNative = performNative
  }

  @MainActor
  func perform(_ execution: WindowingExecution) -> ActionResult {
    guard !Task.isCancelled else { return .success }
    return performNative(execution)
  }
}
