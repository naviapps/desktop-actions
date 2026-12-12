import Foundation
import XCTest

extension XCTestCase {
  func makeTemporaryDirectory(pathExtension: String? = nil) throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = pathExtension.map { base.appendingPathExtension($0) } ?? base
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    addTeardownBlock {
      try? FileManager.default.removeItem(at: directory)
    }
    return directory
  }

  func makeTemporaryApplicationBundleDirectory() throws -> URL {
    try makeTemporaryDirectory(pathExtension: "app")
  }

  func makeTemporaryFile() throws -> URL {
    let file = try makeTemporaryDirectory().appendingPathComponent("empty-file")
    try Data().write(to: file, options: .withoutOverwriting)
    return file
  }

  func makeTemporaryExecutable(_ body: String, in existingDirectory: URL? = nil) throws -> URL {
    let directory = try existingDirectory ?? makeTemporaryDirectory()
    let file = directory.appendingPathComponent("process-fixture")
    try ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    return file
  }
}

func waitForFixturePID(at marker: URL) async throws -> Int32? {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while ContinuousClock.now < deadline {
    // Shell redirection opens the marker before writing the newline-terminated PID.
    if let value = try? String(contentsOf: marker, encoding: .utf8), value.hasSuffix("\n"),
      let pid = Int32(value.dropLast()),
      pid > 0
    {
      return pid
    }
    try await Task.sleep(for: .milliseconds(10))
  }
  return nil
}
