import DesktopActions

struct LiveFocusedWindowController: FocusedWindowControlling {
  private let performNative: (@MainActor @Sendable (WindowingExecution) -> ActionResult)?

  init(
    performNative: (@MainActor @Sendable (WindowingExecution) -> ActionResult)? = nil
  ) {
    self.performNative = performNative
  }

  @MainActor
  func perform(
    _ execution: WindowingExecution, dispatch: @MainActor @Sendable () -> ActionResult
  ) -> ActionResult {
    guard !Task.isCancelled else { return .success }
    return performNative?(execution) ?? dispatch()
  }
}
