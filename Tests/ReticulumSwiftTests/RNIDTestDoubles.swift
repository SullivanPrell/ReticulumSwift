//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import Foundation

@testable import ReticulumSwift

/// An in-memory ``RNIDByteWriter``.
final class RNIDDataWriter: RNIDByteWriter {
  /// Bytes written so far.
  private(set) var data: Data = Data()

  /// Creates an empty writer.
  init() {}

  /// Appends `data` and returns the number of bytes written.
  @discardableResult
  func write(_ data: Data) throws -> Int {
    self.data.append(data)
    return data.count
  }
}

/// An in-memory file system for tests.
///
/// `expandTilde` rewrites a leading `~` to `/home/test` so path-expansion asymmetries
/// (`-g` and `-e`'s `-w` are *not* expanded; `-d`'s `-w` is) are directly assertable.
final class RNIDMemoryFileSystem: RNIDFileSystem {
  /// Files this file system holds, keyed by path.
  private(set) var files: [String: Data]
  /// Substituted for a leading `~`.
  ///
  /// Python: the user's home directory.
  var homeDirectory: String

  /// Creates a file system preloaded with `files`.
  init(files: [String: Data] = [:], homeDirectory: String = "/home/test") {
    self.files = files
    self.homeDirectory = homeDirectory
  }

  /// Rewrites a leading tilde to `homeDirectory`.
  func expandTilde(_ path: String) -> String {
    guard path == "~" || path.hasPrefix("~/") else { return path }
    return homeDirectory + path.dropFirst(1)
  }

  /// Reports whether a file exists at `path`.
  func fileExists(atPath path: String) -> Bool { files[path] != nil }

  /// Reads the file at `path` as bytes.
  func readData(atPath path: String) throws -> Data {
    guard let data = files[path] else { throw RNIDFileSystemError.system(path, .ENOENT) }
    return data
  }

  /// Reads the file at `path` as UTF-8 text.
  func readText(atPath path: String) throws -> String {
    let data = try readData(atPath: path)
    guard let text = String(data: data, encoding: .utf8) else {
      throw RNIDFileSystemError.notUTF8(path)
    }
    return text
  }

  /// Writes `data` to `path`, replacing any existing file.
  func writeData(_ data: Data, atPath path: String) throws { files[path] = data }

  /// Opens `path` for streaming reads.
  func makeReader(atPath path: String) throws -> RNIDByteReader {
    RNIDDataReader(try readData(atPath: path))
  }

  /// Opens `path` for streaming writes.
  func makeWriter(atPath path: String) throws -> RNIDByteWriter {
    let writer = MemoryWriter(path: path, fileSystem: self)
    files[path] = Data()
    return writer
  }

  fileprivate func append(_ data: Data, to path: String) {
    files[path, default: Data()].append(data)
  }

  private final class MemoryWriter: RNIDByteWriter {
    private let path: String
    private weak var fileSystem: RNIDMemoryFileSystem?

    init(path: String, fileSystem: RNIDMemoryFileSystem) {
      self.path = path
      self.fileSystem = fileSystem
    }

    @discardableResult
    func write(_ data: Data) throws -> Int {
      fileSystem?.append(data, to: path)
      return data.count
    }
  }
}

/// Captures output for assertions.
final class RNIDCapturingOutput: RNIDOutput {
  /// Whole lines captured so far.
  private(set) var lines: [String] = []
  /// Partial writes captured so far.
  private(set) var partials: [String] = []

  /// Creates an empty capture.
  init() {}

  /// Captures a whole line.
  func line(_ text: String) { lines.append(text) }
  /// Captures a partial write.
  func partial(_ text: String) { partials.append(text) }

  /// All ``line(_:)`` output joined with newlines, as it would appear on a terminal.
  var text: String { lines.joined(separator: "\n") }

  /// Discards everything captured so far.
  func reset() {
    lines.removeAll()
    partials.removeAll()
  }
}
