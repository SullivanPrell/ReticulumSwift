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

// The I/O seam for the `rnid` port.
//
// Python passes open file handles straight into `create_rsg`, `validate_rsg` and the
// encrypt/decrypt loops (rnid.py:650, :775, :876, :925). Reproducing that faithfully while
// keeping every behaviour drivable from XCTest without touching disk means routing all
// file access through these protocols.

// MARK: - Byte streams

/// A sequential byte source.
///
/// Python: an `io.BufferedReader`.
public protocol RNIDByteReader: AnyObject {
  /// Read up to `count` bytes, returning fewer only at end of stream.
  ///
  /// Python's `file.read(n)` on a regular file returns exactly `n` bytes until EOF, and
  /// the `.rfe` format depends on that: it has no framing, so decryption only re-aligns
  /// because each read consumes exactly one whole encrypted chunk. Conformers must fill
  /// the request unless the stream is exhausted.
  func read(upTo count: Int) throws -> Data
}

/// A sequential byte sink.
///
/// Python: an `io.BufferedWriter`.
public protocol RNIDByteWriter: AnyObject {
  /// Append `data`, returning the number of bytes written. Python: `file.write(data)`.
  @discardableResult
  func write(_ data: Data) throws -> Int
}

/// An in-memory ``RNIDByteReader``.
public final class RNIDDataReader: RNIDByteReader {
  private let data: Data
  private var offset: Int

  /// Creates a reader over `data`.
  public init(_ data: Data) {
    self.data = data
    self.offset = 0
  }

  /// Reads up to `count` bytes from the current offset.
  public func read(upTo count: Int) throws -> Data {
    guard count > 0, offset < data.count else { return Data() }
    let end = min(offset + count, data.count)
    defer { offset = end }
    return data.subdata(in: offset..<end)
  }
}

/// A ``RNIDByteReader`` backed by a real file.
public final class RNIDFileReader: RNIDByteReader {
  private let handle: FileHandle

  /// Opens `url` for reading.
  public init(url: URL) throws {
    handle = try FileHandle(forReadingFrom: url)
  }

  /// Reads up to `count` bytes from the current offset.
  public func read(upTo count: Int) throws -> Data {
    // `FileHandle.read(upToCount:)` may legitimately return a short read; loop so the
    // caller always receives a full chunk until EOF.
    var buffer = Data()
    while buffer.count < count {
      guard let piece = try handle.read(upToCount: count - buffer.count), !piece.isEmpty else {
        break
      }
      buffer.append(piece)
    }
    return buffer
  }

  /// Closes the underlying file handle.
  public func close() { try? handle.close() }
  deinit { try? handle.close() }
}

/// A ``RNIDByteWriter`` backed by a real file, truncated on open.
public final class RNIDFileWriter: RNIDByteWriter {
  private let handle: FileHandle

  /// Creates `url` if needed and truncates it for writing.
  public init(url: URL) throws {
    let descriptor = unsafe open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o666)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  /// Writes `data` and returns the number of bytes written.
  @discardableResult
  public func write(_ data: Data) throws -> Int {
    try handle.write(contentsOf: data)
    return data.count
  }

  deinit { try? handle.close() }
}

// MARK: - File system

/// Everything `rnid` does to the file system, behind one protocol.
public protocol RNIDFileSystem: AnyObject {
  /// Python: `os.path.expanduser(path)`. Applied at ten call sites and skipped at
  /// two; see ``RNIDOperations`` for the full matrix.
  func expandTilde(_ path: String) -> String
  /// Python: `os.path.isfile(path)`.
  func fileExists(atPath path: String) -> Bool
  func readData(atPath path: String) throws -> Data
  /// Python: `open(path, "r", encoding="utf-8").read()`.
  func readText(atPath path: String) throws -> String
  func writeData(_ data: Data, atPath path: String) throws
  func makeReader(atPath path: String) throws -> RNIDByteReader
  func makeWriter(atPath path: String) throws -> RNIDByteWriter
}

/// The real file system.
public final class RNIDRealFileSystem: RNIDFileSystem {
  /// Creates a file system rooted at the real one.
  public init() {}

  /// Rewrites a leading tilde to the user's home directory.
  public func expandTilde(_ path: String) -> String {
    DaemonBootstrap.expandTilde(path)
  }

  /// Reports whether a regular file exists at `path`.
  public func fileExists(atPath path: String) -> Bool {
    var isDirectory: ObjCBool = false
    let exists = unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
    // Python's os.path.isfile is False for directories.
    return exists && !isDirectory.boolValue
  }

  /// Reads the file at `path` as bytes.
  public func readData(atPath path: String) throws -> Data {
    try named(path) { try Data(contentsOf: URL(fileURLWithPath: path)) }
  }

  /// Reads the file at `path` as UTF-8 text.
  public func readText(atPath path: String) throws -> String {
    let data = try readData(atPath: path)
    guard let text = String(data: data, encoding: .utf8) else {
      throw RNIDFileSystemError.notUTF8(path)
    }
    return text
  }

  /// Writes `data` to `path`, replacing any existing file.
  public func writeData(_ data: Data, atPath path: String) throws {
    try named(path) { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
  }

  /// Opens `path` for streaming reads.
  public func makeReader(atPath path: String) throws -> RNIDByteReader {
    try named(path) { try RNIDFileReader(url: URL(fileURLWithPath: path)) }
  }

  /// Opens `path` for streaming writes.
  public func makeWriter(atPath path: String) throws -> RNIDByteWriter {
    try named(path) { try RNIDFileWriter(url: URL(fileURLWithPath: path)) }
  }

  /// Runs `body`, and reports a system error in it as one about `path`.
  private func named<T>(_ path: String, _ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch {
      let cause = (error as? CocoaError)?.underlying ?? error
      guard let cause = cause as? POSIXError else { throw error }
      throw RNIDFileSystemError.system(path, cause.code)
    }
  }
}

/// File system failures, worded as the Python tool reports them.
public enum RNIDFileSystemError: Error, CustomStringConvertible, Equatable {
  /// The system refused the operation on this path.
  case system(String, POSIXErrorCode)
  case notUTF8(String)

  /// Message matching the one Python prints for this failure.
  public var description: String {
    switch self {
    case .system(let path, let code):
      return
        unsafe "[Errno \(code.rawValue)] \(String(cString: strerror(code.rawValue))): '\(path)'"
    case .notUTF8(let path): return "'utf-8' codec can't decode file '\(path)'"
    }
  }
}

// MARK: - Terminal output

/// Everything `rnid` prints.
///
/// Python: bare `print()` calls: no color, no ANSI, no stderr.
public protocol RNIDOutput: AnyObject {
  /// Python: `print(text)`.
  func line(_ text: String)
  /// Python: `print(text, end="")`: the `\r`-prefixed progress line.
  func partial(_ text: String)
}

// MARK: - Injected side effects

/// Composes a message in `$EDITOR`.
///
/// Python: `get_editor_content()` (rnid.py:1034-1059),
/// which needs `subprocess` and therefore can't live in the library target.
public protocol RNIDEditor: AnyObject {
  func composeMessage() throws -> Data
}

/// Waits for a network path.
///
/// Python: `spin(until, msg, timeout)` (rnid.py:1061-1076).
///
/// The return value is advisory: Python **discards** `spin`'s result and re-invokes
/// the predicate itself (rnid.py:259), so the resolver must do the same.
public protocol RNIDPathWaiter: AnyObject {
  @discardableResult
  func wait(until condition: () -> Bool, message: String, timeout: TimeInterval) -> Bool
}
