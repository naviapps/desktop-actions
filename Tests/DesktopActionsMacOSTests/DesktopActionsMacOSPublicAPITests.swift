import DesktopActions
import DesktopActionsMacOS
import XCTest

final class DesktopActionsMacOSPublicAPITests: XCTestCase {
  func testExecutorCanBeCreatedWithoutTestableImport() {
    let executor = ActionExecutor(configuration: ActionExecutorConfiguration())
    let execute: (ActionRequest) async throws(CancellationError) -> ActionExecutionReport = executor
      .execute

    _ = executor
    _ = execute
  }

  func testPublicConfigurationConformancesAreUsableWithoutTestableImport() {
    assertHashableSendable(ActionExecutorConfiguration.LogLevel.self)
    assertSendable(ActionExecutorConfiguration.Permissions.self)
    assertSendable(ActionExecutorConfiguration.self)
  }
}

private func assertHashableSendable<T: Hashable & Sendable>(_: T.Type) {}

private func assertSendable<T: Sendable>(_: T.Type) {}
