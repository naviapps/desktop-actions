import Foundation
import XCTest

final class DesktopActionsSourceBoundaryTests: XCTestCase {
  func testExecutionResultInitializersStayOutOfInternalPublicSurface() throws {
    let resultsRoot = Self.repositoryRoot().appendingPathComponent("Sources/DesktopActions/Results")
    let attemptSource = try String(
      contentsOf: resultsRoot.appendingPathComponent("ActionAttempt.swift"),
      encoding: .utf8
    )
    let outcomeSource = try String(
      contentsOf: resultsRoot.appendingPathComponent("ActionExecutionReport.swift"),
      encoding: .utf8
    )

    XCTAssertFalse(
      containsPublicInitializer(withParameterLabels: ["requiredPermissions"], in: attemptSource),
      "ActionAttempt is an executor observation record; hosts should inspect and decode it, not fabricate execution attempts."
    )
    XCTAssertFalse(
      containsPublicInitializer(withParameterLabels: ["attempts"], in: outcomeSource),
      "ActionExecutionReport attempts should be decoded from validated execution payloads."
    )
  }

  func testActionErrorRawInitializerStaysOutOfPublicSurface() throws {
    let source = try String(
      contentsOf: Self.repositoryRoot()
        .appendingPathComponent("Sources/DesktopActions/Results/ActionError.swift"),
      encoding: .utf8
    )

    XCTAssertFalse(
      containsPublicInitializer(withParameterLabels: ["code"], in: source),
      "ActionError should expose canonical factories, not a raw initializer that can create invalid code-specific payloads."
    )
  }

  func testCoreDoesNotImportNativeAdapters() throws {
    let sourceFiles = try swiftSourceFiles(under: "Sources/DesktopActions")

    XCTAssertFalse(sourceFiles.isEmpty)
    for sourceFile in sourceFiles {
      for module in ["WindowManagementMacOS", "AppKit", "ApplicationServices"] {
        XCTAssertFalse(
          sourceFile.source.containsImport(module),
          "\(sourceFile.relativePath) imports a native adapter into the value facade.")
      }
    }
  }

  private func swiftSourceFiles(under relativeRoot: String) throws -> [SourceFile] {
    let root = Self.repositoryRoot().appendingPathComponent(relativeRoot)
    let urls =
      FileManager.default
      .enumerator(at: root, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" } ?? []

    return
      try urls

      .map { url in
        SourceFile(
          relativePath: url.path.replacingOccurrences(
            of: Self.repositoryRoot().path + "/",
            with: ""
          ),
          source: try String(contentsOf: url, encoding: .utf8)
        )
      }
      .sorted { $0.relativePath < $1.relativePath }
  }

  private func containsPublicInitializer(
    withParameterLabels labels: [String],
    in source: String
  ) -> Bool {
    let labelPattern =
      labels
      .map { #"\b"# + NSRegularExpression.escapedPattern(for: $0) + #"\s*:"# }
      .joined(separator: #"[^{}]*"#)
    let pattern =
      #"(?ms)^\s*(?:@[\w.]+(?:\([^)]*\))?\s*)*public\s+(?:convenience\s+)?init\b[^{}]*"#
      + labelPattern

    return source.range(of: pattern, options: .regularExpression) != nil
  }

  private static func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }
}

private struct SourceFile {
  let relativePath: String
  let source: String
}

extension String {
  fileprivate func containsImport(_ moduleName: String) -> Bool {
    range(
      of: #"(?m)^\s*import\s+"# + NSRegularExpression.escapedPattern(for: moduleName) + #"\b"#,
      options: .regularExpression
    ) != nil
  }
}
