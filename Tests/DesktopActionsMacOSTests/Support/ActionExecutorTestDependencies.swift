import DesktopActionsMacOS

func makeActionExecutorDependencies(
  keyEventPoster: any KeyEventPosting = TestKeyEventPoster(),
  workspace: (any WorkspaceControlling)? = TestWorkspace(),
  frontmostApplicationController: any FrontmostApplicationControlling =
    TestFrontmostApplicationController(),
  appleScriptExecutor: any AppleScriptExecuting = TestAppleScriptExecutor(),
  systemEventsLauncher: any SystemEventsLaunching = TestSystemEventsLauncher(),
  screenCaptureAccessChecker: any ScreenCaptureAccessChecking = TestScreenCaptureAccessChecker(
    result: false),
  makeFocusedWindowController: (@Sendable () -> any FocusedWindowControlling)? = {
    TestFocusedWindowController()
  }
) -> ActionExecutorDependencies {
  ActionExecutorDependencies(
    keyEventPoster: keyEventPoster,
    workspace: workspace,
    frontmostApplicationController: frontmostApplicationController,
    appleScriptExecutor: appleScriptExecutor,
    systemEventsLauncher: systemEventsLauncher,
    screenCaptureAccessChecker: screenCaptureAccessChecker,
    makeFocusedWindowController: makeFocusedWindowController
  )
}
