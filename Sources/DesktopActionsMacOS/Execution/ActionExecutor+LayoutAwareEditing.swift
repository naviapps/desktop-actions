import DesktopActions

struct LayoutAwareEditingAction: Sendable {
  let letter: UInt16
  let shift: Bool

  init?(letter: UInt16, instruction: ActionExecutionContext.Next) {
    guard (0x61...0x7a).contains(letter),
      case .keyEvent(let stroke) = instruction.step.method,
      !instruction.step.isFallback, instruction.requiredPermissions == [.accessibility],
      [.command, [.command, .shift]].contains(stroke.modifiers)
    else { return nil }
    self.letter = letter
    shift = stroke.modifiers.contains(.shift)
  }
}

extension ActionExecutor {
  func executeLayoutAwareEditing(
    _ action: LayoutAwareEditingAction, beforeStep: (@Sendable () async -> Bool)?
  ) async throws(CancellationError) -> ActionResult {
    let outcome = try await dispatchEditingShortcut(
      action, poster: dependencies.keyEventPoster, beforeStep: beforeStep)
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
  _ action: LayoutAwareEditingAction, poster: any KeyEventPosting,
  beforeStep: (@Sendable () async -> Bool)?
) async throws(CancellationError) -> MacOSKeyEvents.EditingOutcome {
  guard !Task.isCancelled else { throw CancellationError() }
  if let beforeStep, !(await beforeStep()) { throw CancellationError() }
  guard !Task.isCancelled else { throw CancellationError() }
  return poster.postEditingKey(letter: action.letter, shift: action.shift)
}
