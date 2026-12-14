import DesktopActions
import Foundation

/// A bounded, cancellable reader for shortcut names from the system Shortcuts CLI.
///
/// Listing never runs a shortcut. Hosts own pickers, caching, permission guidance,
/// and whether names may appear in diagnostics.
public struct ShortcutsCatalog: Sendable {
  private let executableURL: URL
  private let timeout: Duration
  private let maximumOutputByteCount: Int

  /// Creates a catalog reader using `/usr/bin/shortcuts list`.
  ///
  /// Invalid timeouts use ten seconds; output limits below one use one byte.
  public init(timeout: Duration = .seconds(10), maximumOutputByteCount: Int = 1_048_576) {
    self.init(
      executableURL: URL(fileURLWithPath: "/usr/bin/shortcuts"),
      timeout: timeout,
      maximumOutputByteCount: maximumOutputByteCount
    )
  }

  init(
    executableURL: URL, timeout: Duration = .seconds(10), maximumOutputByteCount: Int = 1_048_576
  ) {
    self.executableURL = executableURL
    self.timeout = timeout > .zero ? timeout : .seconds(10)
    self.maximumOutputByteCount = max(1, maximumOutputByteCount)
  }

  /// Returns sorted names, deduplicated by exact UTF-8 spelling.
  /// Preserves case, Unicode spelling, and names such as `Name` or `-Work`.
  ///
  /// Throws ``ShortcutsCatalogError`` for listing failures, or `CancellationError`
  /// when the calling task is cancelled. The child process is stopped and reaped
  /// before returning after cancellation, timeout, or output overflow. Stderr and
  /// partial output are discarded and never included in errors or logs.
  public func shortcutNames() async throws -> [String] {
    try Task.checkCancellation()
    guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
      throw ShortcutsCatalogError.unavailable
    }
    let result: MacOSSubprocess.Completion
    do {
      result = try await MacOSSubprocess.run(
        executable: executableURL, arguments: ["list"], capture: .stdout,
        maximumOutputBytes: UInt64(maximumOutputByteCount), timeout: timeout)
    } catch let failure as MacOSSubprocess.Failure {
      switch failure {
      case .timedOut: throw ShortcutsCatalogError.timedOut
      case .outputLimitExceeded: throw ShortcutsCatalogError.outputLimitExceeded
      case .executionFailed: throw ShortcutsCatalogError.executionFailed
      }
    }
    try Task.checkCancellation()
    guard result.succeeded else { throw ShortcutsCatalogError.executionFailed }
    guard let output = result.output else { throw ShortcutsCatalogError.invalidOutput }
    var seen: Set<Data> = []
    let names = output.components(separatedBy: .newlines).filter { name in
      !name.isEmpty && seen.insert(Data(name.utf8)).inserted
    }
    return names.sorted {
      let comparison = $0.localizedCaseInsensitiveCompare($1)
      guard comparison == .orderedSame else { return comparison == .orderedAscending }
      if $0 != $1 { return $0 < $1 }
      return $0.utf8.lexicographicallyPrecedes($1.utf8)
    }
  }
}

/// A listing failure without shortcut names, paths, or raw process output.
public enum ShortcutsCatalogError: Error, Equatable, Sendable {
  /// The system CLI is missing or not executable.
  case unavailable
  /// The process could not launch, read its output, or exit successfully.
  case executionFailed
  /// Output was not valid UTF-8.
  case invalidOutput
  /// The configured deadline elapsed.
  case timedOut
  /// Stdout exceeded the configured byte limit.
  case outputLimitExceeded
}
