package struct ActionExecutorDependencies: Sendable {
  let keyEventPoster: (any KeyEventPosting)?
  let workspace: (any WorkspaceControlling)?
  let frontmostApplicationController: (any FrontmostApplicationControlling)?
  let systemEventsLauncher: any SystemEventsLaunching
  let screenCaptureAccessChecker: any ScreenCaptureAccessChecking

  var needsStepDetails: Bool {
    keyEventPoster != nil || workspace != nil || frontmostApplicationController != nil
  }

  package init(
    keyEventPoster: (any KeyEventPosting)?,
    workspace: (any WorkspaceControlling)?,
    frontmostApplicationController: (any FrontmostApplicationControlling)?,
    systemEventsLauncher: any SystemEventsLaunching,
    screenCaptureAccessChecker: any ScreenCaptureAccessChecking
  ) {
    self.keyEventPoster = keyEventPoster
    self.workspace = workspace
    self.frontmostApplicationController = frontmostApplicationController
    self.systemEventsLauncher = systemEventsLauncher
    self.screenCaptureAccessChecker = screenCaptureAccessChecker
  }
}

extension ActionExecutorDependencies {
  static var live: Self {
    .init(
      keyEventPoster: nil,
      workspace: nil,
      frontmostApplicationController: nil,
      systemEventsLauncher: LiveSystemEventsLauncher.shared,
      screenCaptureAccessChecker: LiveScreenCaptureAccessChecker()
    )
  }
}
