import Foundation
import IrisCore
import os

/// The newest rows of one scope of History, kept so a start shows them before the server answers, or without a connection.
nonisolated struct HistorySnapshot: Codable, Equatable, Sendable {
  var rows: [Memo]
  /// The server the rows came from: rows of another server are never shown.
  var server: String
  /// When the server said so.
  var at: Date
}

/// One JSON file per scope (`history-<scope>.json`); without a `folder` nothing outlives the process (fakes and tests). It holds the
/// rows of one server only, so a save that arrives after a switch is dropped whatever order the two reach the actor in.
actor HistorySnapshotStore {
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "history")
  private let folder: URL?
  private let delay: Duration
  private var server: String?
  private var memory: [HistoryScope: HistorySnapshot] = [:]
  /// Saved and not written yet.
  private var pending: [HistoryScope: HistorySnapshot] = [:]
  private var waiting: Task<Void, Never>?

  /// - Parameter delay: The least time between two writes.
  init(folder: URL? = nil, server: String? = nil, delay: Duration = .seconds(2)) {
    self.folder = folder
    self.server = server
    self.delay = delay
  }

  /// The saved connection is `server` now. Another one than before, or none: a waiting save is cancelled and every file goes.
  func use(server: String?) {
    if let server, server == self.server { return }
    self.server = server
    waiting?.cancel()
    waiting = nil
    pending = [:]
    memory = [:]
    for scope in HistoryScope.allCases { removeFile(of: scope) }
  }

  /// The server is `server` and was not known before (the Keychain could not be read): the files stay, and `load` never shows
  /// the rows of another one. A store that already has a server keeps it.
  func adopt(server: String) {
    if self.server == nil { self.server = server }
  }

  /// The last rows of `scope` on `server`; nil when there are none, they are another server's or the file cannot be read.
  func load(_ scope: HistoryScope, server: String) -> HistorySnapshot? {
    guard server == self.server else { return nil }
    guard let snapshot = pending[scope] ?? memory[scope] ?? read(scope) else { return nil }
    guard snapshot.server == server else {
      removeFile(of: scope)
      return nil
    }
    return snapshot
  }

  /// Keeps `snapshot`, written with the next write (at most one per `delay`).
  func save(_ snapshot: HistorySnapshot, scope: HistoryScope) {
    guard snapshot.server == server else { return }
    pending[scope] = snapshot
    guard waiting == nil else { return }
    waiting = Task { [delay] in
      guard (try? await Task.sleep(for: delay)) != nil else { return }
      flush()
    }
  }

  /// Writes what waits now (the app leaves the screen).
  func flush() {
    waiting?.cancel()
    waiting = nil
    let due = pending
    pending = [:]
    for (scope, snapshot) in due { write(snapshot, scope: scope) }
  }

  private func url(of scope: HistoryScope) -> URL? {
    folder?.appending(path: "history-\(scope.rawValue).json", directoryHint: .notDirectory)
  }

  private func read(_ scope: HistoryScope) -> HistorySnapshot? {
    guard let url = url(of: scope) else { return nil }
    do {
      return try IrisJSON.makeDecoder().decode(HistorySnapshot.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      Self.logger.error("history snapshot unreadable: \(String(describing: error), privacy: .private)")
      return nil
    }
  }

  private func write(_ snapshot: HistorySnapshot, scope: HistoryScope) {
    guard let folder, let url = url(of: scope) else {
      memory[scope] = snapshot
      return
    }
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try IrisJSON.makeEncoder().encode(snapshot)
        .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      Self.logger.error("history snapshot not saved: \(String(describing: error), privacy: .private)")
    }
  }

  private func removeFile(of scope: HistoryScope) {
    guard let url = url(of: scope) else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile {
      return
    } catch {
      Self.logger.error("history snapshot not removed: \(String(describing: error), privacy: .private)")
    }
  }
}
