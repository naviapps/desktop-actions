import DesktopActions
import Foundation

/// Runs AppleScript in an owned subprocess and projects its sanitized failure.
struct LiveAppleScriptExecutor: AppleScriptExecuting {
  private let executableURL: URL

  init(executableURL: URL = URL(fileURLWithPath: "/usr/bin/osascript")) {
    self.executableURL = executableURL
  }

  func execute(source: String) async throws(CancellationError) -> Result<
    Void, AppleScriptExecutionFailure
  > {
    if Task.isCancelled { throw CancellationError() }
    do {
      let result = try await MacOSSubprocess.run(
        executable: executableURL, arguments: ["-l", "AppleScript", "-e", source],
        capture: .appleScriptError, maximumOutputBytes: 65_536)
      if Task.isCancelled { throw CancellationError() }
      guard result.succeeded else {
        return .failure(.init(appleScriptErrorNumber: result.errorNumber))
      }
      return .success(())
    } catch {
      if Task.isCancelled || error is CancellationError { throw CancellationError() }
      // Do not expose raw stderr, script text, arguments or unbounded child output.
      return .failure(.init(message: "AppleScript process could not complete"))
    }
  }
}
