import DesktopActions
import XCTest

func ownedAppleScriptStep(
  _ source: String, launchesSystemEvents: Bool = false, usesAccessibility: Bool = false,
  isFallback: Bool = false
) -> ActionStep {
  .init(
    method: .appleScript(
      source: source, launchesSystemEvents: launchesSystemEvents,
      usesAccessibility: usesAccessibility),
    isFallback: isFallback)
}

// Keep the production prerequisites and fallback, using a script with no desktop effects.
func replacingAppleScript(in plan: ActionPlan, with source: String = "return 1") -> ActionPlan {
  var scriptCount = 0
  let steps = plan.steps.map { step in
    guard case .appleScript(_, let launchesSystemEvents, let usesAccessibility) = step.method else {
      return step
    }
    scriptCount += 1
    return ownedAppleScriptStep(
      source, launchesSystemEvents: launchesSystemEvents, usesAccessibility: usesAccessibility,
      isFallback: step.isFallback)
  }
  XCTAssertEqual(scriptCount, 1)
  return .init(steps: steps, platform: plan.platform)
}
