import Foundation
import XCTest

final class DesktopActionsSourceBoundaryTests: XCTestCase {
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
