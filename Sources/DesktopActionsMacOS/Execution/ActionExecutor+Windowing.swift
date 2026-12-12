import DesktopActions

extension ActionExecutor {
  func executeWindowing(_ execution: WindowingExecution) async throws(CancellationError)
    -> ActionResult
  {
    try checkCancellation()
    do {
      let controller = dependencies.makeFocusedWindowController()
      try await controller.perform(execution)
    } catch {
      try checkCancellation()
      return windowingResult(for: error)
    }
    try checkCancellation()
    return .success
  }

  private func windowingResult(for error: FocusedWindowControlError) -> ActionResult {
    switch error {
    case .accessibilityNotTrusted:
      return permissionDeniedResult(.accessibility)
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
    case .displayNotFound(let screen):
      return notFoundResult("Window screen not found: \(screen)")
    case .unexpected(let description):
      return focusedWindowFailure(reason: "unexpected error: \(description)")
    }
  }

  private func focusedWindowFailure(reason: String) -> ActionResult {
    internalErrorResult("Focused-window action failed: \(reason)")
  }
}
