import DesktopActions
import Foundation

struct LiveScreenCaptureProcessRunner: ScreenCaptureProcessRunning {
  private let executableURL: URL

  init(executableURL: URL = URL(fileURLWithPath: "/usr/sbin/screencapture")) {
    self.executableURL = executableURL
  }

  func run(arguments: [String]) async throws {
    let result = try await MacOSSubprocess.run(executable: executableURL, arguments: arguments)
    try Task.checkCancellation()
    switch result.termination {
    case .exited(0): return
    case .exited(let status), .signaled(let status):
      throw ScreenCaptureProcessFailure(terminationStatus: status)
    }
  }
}
