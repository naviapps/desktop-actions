import DesktopActions

extension ActionExecutor {
  func checkedNativeStepResult(
    _ outcome: ActionExecutionContext.NativeOutcome,
    warningCode: ActionErrorCode = .permissionDenied
  ) throws(CancellationError) -> ActionResult? {
    try checkCancellation()
    if let diagnostic = outcome.diagnostic {
      configuration.log(diagnostic.isWarning ? .warning : .error, diagnostic.message)
    } else if case .failure(let error) = outcome.result {
      return failureResult(error, logLevel: error.code == warningCode ? .warning : .error)
    }
    return outcome.result
  }

  func invalidInputResult(_ message: String) -> ActionResult {
    failureResult(.invalidInput(message), logLevel: .warning)
  }

  func permissionDeniedResult(_ permission: ActionPermission) -> ActionResult {
    failureResult(.permissionDenied(permission), logLevel: .warning)
  }

  func notFoundResult(_ message: String) -> ActionResult {
    failureResult(.notFound(message), logLevel: .error)
  }

  func openFailedResult(_ message: String) -> ActionResult {
    failureResult(.openFailed(message), logLevel: .error)
  }

  func internalErrorResult(_ message: String) -> ActionResult {
    failureResult(.internalError(message), logLevel: .error)
  }

  func failureResult(
    _ error: ActionError,
    logLevel: ActionExecutorConfiguration.LogLevel
  ) -> ActionResult {
    configuration.log(logLevel, error.diagnosticMessage)
    return .failure(error)
  }
}
