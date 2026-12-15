import DesktopActions

extension ActionExecutor {
  func executeLayoutAwareEditing(
    letter: UInt8, shift: Bool, beforeStep: (@Sendable () async -> Bool)?,
    context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionResult? {
    let outcome = try await Self.dispatchEditingShortcut(
      letter: letter, shift: shift, poster: dependencies.keyEventPoster, beforeStep: beforeStep,
      context: context, id: id)
    return try checkedNativeStepResult(outcome, warningCode: .unsupportedAction)
  }

  @MainActor
  private static func dispatchEditingShortcut(
    letter: UInt8, shift: Bool, poster: (any KeyEventPosting)?,
    beforeStep: (@Sendable () async -> Bool)?, context: ActionExecutionContext, id: UInt64
  ) async throws(CancellationError) -> ActionExecutionContext.NativeOutcome {
    guard !Task.isCancelled else { throw CancellationError() }
    if let beforeStep, !(await beforeStep()) { throw CancellationError() }
    guard !Task.isCancelled else { throw CancellationError() }
    if let poster { return (poster.postEditingKey(letter: UInt16(letter), shift: shift), nil) }
    return context.performNativeStep(id: id)
  }
}
