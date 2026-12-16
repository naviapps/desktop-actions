import DesktopActions

extension ActionExecutor {
  func executeWindowing(
    _ execution: WindowingExecution,
    using makeController: @Sendable () -> any FocusedWindowControlling
  ) async throws(CancellationError) -> ActionResult? {
    try checkCancellation()
    let result = try await Self.performWindowing(execution, controller: makeController())
    return try checkedNativeStepResult((result, nil))
  }

  @MainActor
  private static func performWindowing(
    _ execution: WindowingExecution, controller: any FocusedWindowControlling
  ) throws(CancellationError) -> ActionResult {
    guard !Task.isCancelled else { throw CancellationError() }
    return controller.perform(execution)
  }
}
