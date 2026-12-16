import DesktopActions

extension ActionExecutor {
  @MainActor
  static func performWorkspaceStep(context: ActionExecutionContext, id: UInt64)
    throws(CancellationError) -> ActionExecutionContext.NativeOutcome
  {
    guard !Task.isCancelled else { throw CancellationError() }
    return context.performNativeStep(id: id)
  }

  func executeLaunchApplication(_ target: String)
    async throws(CancellationError) -> ActionResult
  {
    try checkCancellation()
    let result = try await dependencies.workspace.launchApplication(target)
    try checkCancellation()
    switch result {
    case .requestAccepted: return .success
    case .failed(.pathNotFound): return notFoundResult("Application path does not exist")
    case .failed(.invalidPath):
      return invalidInputResult("Application path must point to an .app bundle")
    case .failed(.unresolved): return notFoundResult("Unable to resolve application")
    case .failed(.pathOpenFailed): return openFailedResult("Failed to launch application at path")
    case .failed(.namedOpenFailed): return openFailedResult("Failed to launch application by name")
    case .failed(.registeredOpenFailed):
      return openFailedResult("Failed to launch application by bundle identifier")
    }
  }
}
