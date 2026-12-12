import DesktopActions

extension ActionExecutor {
  func executeWindowing(_ execution: WindowingExecution) async throws(CancellationError)
    -> ActionResult
  {
    try checkCancellation()
    let result: ActionResult
    do {
      let controller = dependencies.makeFocusedWindowController()
      result = try await controller.perform(execution)
    } catch {
      try checkCancellation()
      result = windowingResult(for: error)
    }
    try checkCancellation()
    if case .failure(let error) = result {
      return failureResult(error, logLevel: error.code == .permissionDenied ? .warning : .error)
    }
    return result
  }

  private func windowingResult(for error: FocusedWindowControlError) -> ActionResult {
    switch error {
    case .accessibilityNotTrusted:
      return .failure(.permissionDenied(.accessibility))
    case .targetWindowUnavailable:
      return .skipped(.noFocusedWindow)
    case .invalidAccessibilityValue(let operation):
      return focusedWindowFailure(
        reason: "invalid Accessibility window value during \(operation)"
      )
    case .unsupportedAccessibilityOperation(let operation):
      return focusedWindowFailure(
        reason: "unsupported Accessibility window operation: \(operation)"
      )
    case .accessibilityOperationFailed(let error):
      return focusedWindowFailure(reason: "Accessibility window operation failed: \(error)")
    case .unexpected(let description):
      return focusedWindowFailure(reason: "unexpected error: \(description)")
    }
  }

  private func focusedWindowFailure(reason: String) -> ActionResult {
    .failure(.internalError("Focused-window action failed: \(reason)"))
  }
}
