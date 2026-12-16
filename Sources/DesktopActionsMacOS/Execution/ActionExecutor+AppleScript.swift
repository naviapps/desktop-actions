import DesktopActions

extension ActionExecutor {
  func runAppleScript(_ source: String, using executor: any AppleScriptExecuting)
    async throws(CancellationError) -> ActionResult
  {
    try checkCancellation()

    switch try await executor.execute(source: source) {
    case .success:
      return .success
    case .failure(let error):
      return failureResult(
        .appleScriptExecutionFailure(
          appleScriptErrorNumber: error.appleScriptErrorNumber, message: error.message),
        logLevel: .error)
    }
  }
}
