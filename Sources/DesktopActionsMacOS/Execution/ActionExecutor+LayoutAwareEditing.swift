import DesktopActions

extension ActionExecutor {
  func executeLayoutAwareEditing(
    letter: UInt8, shift: Bool, beforeStep: (@Sendable () async -> Bool)?
  ) async throws(CancellationError) -> ActionResult {
    let outcome = try await dispatchEditingShortcut(
      letter: letter, shift: shift, poster: dependencies.keyEventPoster, beforeStep: beforeStep)
    try checkCancellation()
    switch outcome {
    case .posted:
      return .success
    case .unavailableLayout:
      return failureResult(
        .unsupportedAction(
          "The current keyboard layout cannot safely perform this editing action."),
        logLevel: .warning)
    case .postingFailed:
      return internalErrorResult("Failed to post key stroke event")
    }
  }
}

@MainActor
private func dispatchEditingShortcut(
  letter: UInt8, shift: Bool, poster: any KeyEventPosting,
  beforeStep: (@Sendable () async -> Bool)?
) async throws(CancellationError) -> MacOSKeyEvents.EditingOutcome {
  guard !Task.isCancelled else { throw CancellationError() }
  if let beforeStep, !(await beforeStep()) { throw CancellationError() }
  guard !Task.isCancelled else { throw CancellationError() }
  return poster.postEditingKey(letter: UInt16(letter), shift: shift)
}
