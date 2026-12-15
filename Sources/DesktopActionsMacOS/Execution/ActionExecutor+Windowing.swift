import DesktopActions

extension ActionExecutor {
  func executeWindowing(
    _ execution: WindowingExecution, context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionResult? {
    try checkCancellation()
    let controller = dependencies.makeFocusedWindowController?()
    let (result, diagnostic) = try await Self.performWindowing(
      execution, controller: controller, context: context, id: id)
    try checkCancellation()
    if let diagnostic {
      configuration.log(diagnostic.isWarning ? .warning : .error, diagnostic.message)
    } else if case .failure(let error) = result {
      return failureResult(error, logLevel: error.code == .permissionDenied ? .warning : .error)
    }
    return result
  }

  @MainActor
  private static func performWindowing(
    _ execution: WindowingExecution, controller: (any FocusedWindowControlling)?,
    context: ActionExecutionContext, id: UInt64
  ) throws(CancellationError) -> (ActionResult?, ActionExecutionContext.WindowDiagnostic?) {
    guard !Task.isCancelled else { throw CancellationError() }
    if let controller { return (controller.perform(execution), nil) }
    return context.performFocusedWindow(id: id)
  }
}
