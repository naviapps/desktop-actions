import DesktopActions
import DesktopActionsMacOS

struct TestFrontmostApplicationController: FrontmostApplicationControlling {
  let hideResult: ActionResult
  let terminateResult: ActionResult

  init(
    hideResult: ActionResult = .success,
    terminateResult: ActionResult = .success
  ) {
    self.hideResult = hideResult
    self.terminateResult = terminateResult
  }

  func hideFrontmostApplication() async -> ActionResult {
    hideResult
  }

  func terminateFrontmostApplication() async -> ActionResult {
    terminateResult
  }
}
