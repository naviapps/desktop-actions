import DesktopActions

/// Executes actions using live macOS integrations.
public actor ActionExecutor {
  let configuration: ActionExecutorConfiguration
  let dependencies: ActionExecutorDependencies

  /// Creates an executor with live dependencies.
  ///
  /// - Parameter configuration: Host-provided execution hooks and diagnostics.
  public init(configuration: ActionExecutorConfiguration = .init()) {
    self.init(configuration: configuration, dependencies: .live)
  }

  /// Executes an action.
  ///
  /// - Parameter action: The action to execute.
  /// - Returns: The ordered execution outcome.
  /// - Throws: `CancellationError` when the calling task is cancelled.
  public func execute(_ action: ActionRequest) async throws(CancellationError)
    -> ActionExecutionReport
  {
    try await executeAction(action, beforeStep: nil)
  }

  /// Executes an action with a host authorization check around permission preparation and dispatch.
  ///
  /// The check runs before control and Automation hooks and any System Events launch,
  /// and again before each step's dispatch, even if its prerequisites failed. If Screen Recording
  /// access is denied, the check runs before the host's recovery hook and again when it returns.
  /// The check may run multiple times per step. Returning false throws `CancellationError` and
  /// abandons the plan. It does not hold focus through asynchronous work or undo a started request.
  public func execute(
    _ action: ActionRequest,
    beforeStep: @escaping @Sendable () async -> Bool
  ) async throws(CancellationError) -> ActionExecutionReport {
    try await executeAction(action, beforeStep: beforeStep)
  }

  package init(
    configuration: ActionExecutorConfiguration = .init(),
    dependencies: ActionExecutorDependencies
  ) {
    self.configuration = configuration
    self.dependencies = dependencies
  }

  package func execute(plan: ActionPlan) async throws(CancellationError) -> ActionExecutionReport {
    try checkCancellation()
    guard plan.platform == .macOS else {
      return .init(
        result: failureResult(
          .unsupportedAction("Cannot execute an action plan for another platform."),
          logLevel: .warning))
    }
    return try await execute(context: .init(plan: plan))
  }

  private func executeAction(
    _ action: ActionRequest, beforeStep: (@Sendable () async -> Bool)?
  ) async throws(CancellationError) -> ActionExecutionReport {
    try checkCancellation()
    return try await execute(context: .init(action: action), beforeStep: beforeStep)
  }

  private func execute(
    context: ActionExecutionContext,
    beforeStep: (@Sendable () async -> Bool)? = nil
  ) async throws(CancellationError) -> ActionExecutionReport {
    try checkCancellation()
    let clock = ContinuousClock()
    while let next = context.next() {
      try checkCancellation()
      let start = clock.now
      let failure = try await prerequisiteFailure(next.prerequisites, beforeStep: beforeStep)
      let result: ActionResult?
      if case .macosEditingKey(let letter, let shift) = next.step.method, failure == nil {
        result = try await executeLayoutAwareEditing(
          letter: letter, shift: shift, beforeStep: beforeStep, context: context, id: next.id)
      } else {
        try await checkBeforeStep(beforeStep)
        if let failure {
          if case .failure(let error) = failure, error.permission == .screenRecording {
            await configuration.permissions.onScreenRecordingRequired()
            try await checkBeforeStep(beforeStep)
          }
          result = failure
        } else {
          result = try await execute(next, context: context)
        }
      }
      try checkCancellation()
      context.record(result, id: next.id, duration: clock.now - start)
    }
    let report = context.report()
    if report.notifyAutomationDenied {
      try checkCancellation()
      await configuration.permissions.onAutomationDenied(report.automationErrorNumber)
      try checkCancellation()
    }
    return report.outcome
  }

  private func execute(_ next: ActionExecutionContext.Next, context: ActionExecutionContext)
    async throws(CancellationError) -> ActionResult?
  {
    try checkCancellation()
    switch next.step.method {
    case .invalidInput(let message):
      return invalidInputResult(message)
    case .keyEvent(let event):
      return try checkedNativeStepResult(
        dependencies.keyEventPoster.map { ($0.postKeyStroke(event), nil) }
          ?? context.performNativeStep(id: next.id))
    case .systemKey(let code):
      return try checkedNativeStepResult(
        dependencies.keyEventPoster.map { ($0.postSystemKey(code), nil) }
          ?? context.performNativeStep(id: next.id))
    case .macosEditingKey:
      return invalidInputResult("Unexpected prepared keyboard instruction")
    case .appleScript(let source, _, _):
      if let executor = dependencies.appleScriptExecutor {
        return try await runAppleScript(source, using: executor)
      }
      return try checkedNativeStepResult(await context.performSubprocessStep(id: next.id))
    case .openURL, .openFolder, .runShortcut:
      let outcome = try await Self.performMainThreadStep(context: context, id: next.id)
      return try checkedNativeStepResult(outcome)
    case .launchApplication(let value):
      if let workspace = dependencies.workspace {
        return try checkedNativeStepResult(
          (try await workspace.launchApplication(value), nil), warningCode: .invalidInput)
      }
      return try checkedNativeStepResult(await context.performApplicationLaunch(id: next.id))
    case .hideFrontmostApplication, .terminateFrontmostApplication:
      if let controller = dependencies.frontmostApplicationController {
        let result =
          next.step.method == .hideFrontmostApplication
          ? await controller.hideFrontmostApplication()
          : await controller.terminateFrontmostApplication()
        return try checkedNativeStepResult((result, nil))
      }
      return try checkedNativeStepResult(
        await Self.performMainThreadStep(context: context, id: next.id))
    case .lockSession, .toggleDesktop, .windowsPhysicalKey:
      return failureResult(
        .unsupportedAction("This instruction requires Windows."), logLevel: .warning)
    case .screenCapture(let arguments):
      if let runner = dependencies.screenCaptureProcessRunner {
        return try await executeScreenCapture(arguments: arguments, using: runner)
      }
      return try checkedNativeStepResult(await context.performSubprocessStep(id: next.id))
    case .windowing(let execution):
      return try await executeWindowing(execution, context: context, id: next.id)
    }
  }

  @MainActor
  static func performMainThreadStep(context: ActionExecutionContext, id: UInt64)
    throws(CancellationError) -> ActionExecutionContext.NativeOutcome
  {
    guard !Task.isCancelled else { throw CancellationError() }
    return context.performNativeStep(id: id)
  }

  private func prerequisiteFailure(
    _ prerequisites: [ActionExecutionContext.Prerequisite],
    beforeStep: (@Sendable () async -> Bool)?
  ) async throws(CancellationError) -> ActionResult? {
    for prerequisite in prerequisites {
      if prerequisite == .screenRecording {
        try checkCancellation()
      } else {
        try await checkBeforeStep(beforeStep)
      }
      let isReady: Bool
      let permission: ActionPermission
      switch prerequisite {
      case .accessibility, .syntheticKeyEvents:
        permission = .accessibility
        isReady = await configuration.permissions.ensureControl(
          prerequisite == .syntheticKeyEvents ? .syntheticKeyEvents : .accessibility)
      case .startSystemEvents:
        guard await dependencies.systemEventsLauncher.ensureRunning() else {
          try await checkBeforeStep(beforeStep)
          return internalErrorResult("System Events is not running")
        }
        continue
      case .automation:
        permission = .automation
        isReady = await configuration.permissions.ensureAutomation()
      case .screenRecording:
        permission = .screenRecording
        isReady = dependencies.screenCaptureAccessChecker.hasAccess()
      }

      try checkCancellation()
      guard !isReady else { continue }
      return permissionDeniedResult(permission)
    }

    return nil
  }

  private func checkBeforeStep(_ beforeStep: (@Sendable () async -> Bool)?)
    async throws(CancellationError)
  {
    try checkCancellation()
    if let beforeStep {
      guard await beforeStep() else { throw CancellationError() }
      try checkCancellation()
    }
  }

  func checkCancellation() throws(CancellationError) {
    if Task.isCancelled { throw CancellationError() }
  }
}
