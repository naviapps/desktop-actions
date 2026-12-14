import DesktopActions

extension ActionExecutor {
  func executeWindowing(
    _ execution: WindowingExecution, dispatch: @MainActor @Sendable () -> ActionResult
  ) async throws(CancellationError)
    -> ActionResult
  {
    try checkCancellation()
    let controller = dependencies.makeFocusedWindowController()
    let result = await controller.perform(execution, dispatch: dispatch)
    try checkCancellation()
    if case .failure(let error) = result {
      return failureResult(error, logLevel: error.code == .permissionDenied ? .warning : .error)
    }
    return result
  }
}
