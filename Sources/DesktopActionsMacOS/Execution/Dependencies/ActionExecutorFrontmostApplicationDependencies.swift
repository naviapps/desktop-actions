import DesktopActions

package protocol FrontmostApplicationControlling: Sendable {
  func hideFrontmostApplication() async -> ActionResult
  func terminateFrontmostApplication() async -> ActionResult
}
