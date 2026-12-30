import Foundation
import os

/// What went wrong with a file of things that wait on this device. It names the kind only: never a path, never content.
public enum DurableFileProblem: String, Sendable {
  /// The file is there and cannot be read now (a locked phone). It stays as it is and is read again later.
  case unreadable
  /// The file could not be decoded. It was set aside next to its old place and is kept.
  case quarantined
  /// The file could not be written.
  case unsaved
}

/// One JSON file that is never lost without a word: "no file" is `nil`, a file that cannot be read is an error, and one that does
/// not decode is set aside, never overwritten or deleted. The caller loads before it saves, so a save never lands on a file nobody
/// has read. Date coding and file protection belong to the store that owns the file.
public struct DurableFile<Value: Codable & Sendable>: Sendable {
  /// Told of every problem: the store's name and the kind.
  public typealias OnProblem = @Sendable (_ store: String, _ problem: DurableFileProblem) -> Void

  private let url: URL
  private let name: String
  private let options: Data.WritingOptions
  private let makeEncoder: @Sendable () -> JSONEncoder
  private let makeDecoder: @Sendable () -> JSONDecoder
  private let now: @Sendable () -> Date
  private let onProblem: OnProblem

  /// - Parameter name: What the store is called in a problem report.
  public init(
    url: URL, name: String, options: Data.WritingOptions = .atomic,
    makeEncoder: @escaping @Sendable () -> JSONEncoder = { JSONEncoder() },
    makeDecoder: @escaping @Sendable () -> JSONDecoder = { JSONDecoder() },
    now: @escaping @Sendable () -> Date = { Date() }, onProblem: @escaping OnProblem = { _, _ in }
  ) {
    self.url = url
    self.name = name
    self.options = options
    self.makeEncoder = makeEncoder
    self.makeDecoder = makeDecoder
    self.now = now
    self.onProblem = onProblem
  }

  /// `nil` without a file, and after one that does not decode was set aside. Throws while the file cannot be read or set aside.
  public func load() throws -> Value? {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      report(.unreadable, error)
      throw error
    }
    do {
      return try makeDecoder().decode(Value.self, from: data)
    } catch let undecodable {
      do {
        try setAside()
      } catch {
        report(.unreadable, error)
        throw error
      }
      report(.quarantined, undecodable)
      return nil
    }
  }

  public func save(_ value: Value) throws {
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try makeEncoder().encode(value).write(to: url, options: options)
    } catch {
      report(.unsaved, error)
      throw error
    }
  }

  /// Deletes the file, not what was set aside.
  public func remove() throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      return
    } catch {
      report(.unsaved, error)
      throw error
    }
  }

  /// `ask-answers.quarantined-20261230T101500Z.json`, next to `ask-answers.json`. A second one in the same second gets a counter.
  private func setAside() throws {
    let directory = url.deletingLastPathComponent()
    let stamp = now().formatted(Date.ISO8601FormatStyle(timeZone: .gmt).dateSeparator(.omitted).timeSeparator(.omitted))
    let base = "\(url.deletingPathExtension().lastPathComponent).quarantined-\(stamp)"
    var target = directory.appending(path: "\(base).json")
    var counter = 1
    while FileManager.default.fileExists(atPath: target.path) {
      counter += 1
      target = directory.appending(path: "\(base)-\(counter).json")
    }
    try FileManager.default.moveItem(at: url, to: target)
  }

  private func report(_ problem: DurableFileProblem, _ error: any Error) {
    Logger(subsystem: "com.jkrumm.iris", category: "durable-file").error(
      "\(name, privacy: .public) \(problem.rawValue, privacy: .public): \(String(describing: error), privacy: .private)"
    )
    onProblem(name, problem)
  }
}
