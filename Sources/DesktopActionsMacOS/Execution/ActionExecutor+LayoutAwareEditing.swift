import DesktopActions

extension ActionExecutor {
  func executeLayoutAwareEditing(
    step: ActionStep?, beforeStep: (@Sendable () async -> Bool)?,
    context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionResult? {
    let outcome = try await Self.dispatchEditingShortcut(
      step: step, poster: dependencies.keyEventPoster, beforeStep: beforeStep, context: context,
      id: id)
    return try checkedNativeStepResult(outcome, warningCode: .unsupportedAction)
  }

  @MainActor
  private static func dispatchEditingShortcut(
    step: ActionStep?, poster: (any KeyEventPosting)?,
    beforeStep: (@Sendable () async -> Bool)?, context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionExecutionContext.NativeOutcome {
    guard !Task.isCancelled else { throw CancellationError() }
    if let beforeStep, !(await beforeStep()) { throw CancellationError() }
    guard !Task.isCancelled else { throw CancellationError() }
    if let poster, case .macosEditingKey(let letter, let shift) = step?.method {
      return (poster.postEditingKey(letter: UInt16(letter), shift: shift), nil)
    }
    return context.performNativeStep(id: id)
  }
}
