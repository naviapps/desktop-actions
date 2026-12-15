import DesktopActions

extension ActionExecutor {
  func executeWindowing(
    _ execution: WindowingExecution, context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionResult? {
    try checkCancellation()
    let controller = dependencies.makeFocusedWindowController?()
    let outcome = try await Self.performWindowing(
      execution, controller: controller, context: context, id: id)
    return try checkedNativeStepResult(outcome)
  }

  @MainActor
  private static func performWindowing(
    _ execution: WindowingExecution, controller: (any FocusedWindowControlling)?,
    context: ActionExecutionContext, id: UInt64
  ) throws(CancellationError) -> ActionExecutionContext.NativeOutcome {
    guard !Task.isCancelled else { throw CancellationError() }
    if let controller { return (controller.perform(execution), nil) }
    return context.performNativeStep(id: id)
  }
}
