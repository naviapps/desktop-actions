import CDesktopActions

extension ActionRunner {
  /// Runs requests in order with shared capacity/deadline arbitration. Timeout,
  /// cancellation and capacity rejection always stop the sequence: a native
  /// worker may still be acknowledging cancellation. Completed failures/skips
  /// follow explicit host policy. Empty input completes without invoking work.
  public func runSequence(
    _ actions: [ActionRequest],
    failureBehavior: ActionSequenceFailureBehavior,
    exemptFromTimeout: @Sendable (ActionRequest) -> Bool = { _ in false },
    operation:
      @escaping @Sendable (ActionRequest) async throws(CancellationError) -> ActionExecutionReport
  ) async -> ActionSequenceReport {
    await Self.runSequence(actions, failureBehavior: failureBehavior) { action in
      await run(action, exemptFromTimeout: exemptFromTimeout(action), operation: operation)
    }
  }

  /// Runs a host sequence through the same Rust state machine.
  /// The operation executes in caller isolation and supplies each step's delivery.
  /// Use the bounded runner for native work and report host-local steps directly.
  public static func runSequence<Steps: RandomAccessCollection>(
    _ steps: Steps, failureBehavior: ActionSequenceFailureBehavior,
    isolation _: isolated (any Actor)? = #isolation,
    operation: (Steps.Element) async -> ActionRunResult
  ) async -> ActionSequenceReport where Steps.Element: Sendable {
    let sequence = SequenceState(count: steps.count, failureBehavior: failureBehavior)
    var results: [ActionRunResult] = []
    while true {
      if Task.isCancelled { desktop_actions_sequence_cancel(sequence.handle) }
      let id = desktop_actions_sequence_next(sequence.handle)
      guard id != 0 else { break }
      let index = steps.index(steps.startIndex, offsetBy: id - 1)
      let result = await operation(steps[index])
      precondition(desktop_actions_sequence_record(sequence.handle, id, result.sequenceCode) == 0)
      results.append(result)
    }
    let summary = desktop_actions_sequence_summary(sequence.handle)
    guard let status = ActionSequenceStatus(rawValue: summary.status),
      summary.recorded_count == results.count
    else { preconditionFailure("Native action sequence and Swift projection differ") }
    return .init(
      status: status, results: results,
      allActionsSucceeded: summary.all_actions_succeeded != 0)
  }
}

private final class SequenceState {
  let handle: OpaquePointer
  init(count: Int, failureBehavior: ActionSequenceFailureBehavior) {
    precondition(
      desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION,
      "Unsupported native DesktopActions ABI")
    handle = desktop_actions_sequence_create(count, failureBehavior.rawValue)!
  }
  deinit { desktop_actions_sequence_destroy(handle) }
}

extension ActionRunResult {
  fileprivate var sequenceCode: UInt32 {
    switch self {
    case .completed(let report):
      switch report.finalResult {
      case .success: 1
      case .failure: 2
      case .skipped: 3
      }
    case .cancelled: 4
    case .timedOut: 5
    case .busy: 6
    }
  }
}
