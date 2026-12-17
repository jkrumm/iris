import Foundation
import IrisCore
import os

/// What the Agents tab showed last, kept so it can be shown again without a connection.
nonisolated struct AgentsSnapshot: Codable, Equatable, Sendable {
  var asks: [Ask]
  var pins: [Pin]
  var at: Date
  /// The server the state came from: a snapshot of another server is never shown (nil for one saved before this was kept, and for
  /// a device with no server).
  var server: String?
}

/// One JSON file for the last snapshot; without a `url` nothing outlives the process (fakes and tests).
actor AgentsSnapshotStore {
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "agents")
  private let url: URL?
  private var memory: AgentsSnapshot?

  init(url: URL? = nil) {
    self.url = url
  }

  func load() -> AgentsSnapshot? {
    guard let url else { return memory }
    guard let data = try? Data(contentsOf: url) else { return nil }
    do {
      return try IrisJSON.makeDecoder().decode(AgentsSnapshot.self, from: data)
    } catch {
      Self.logger.error("agents snapshot unreadable: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  func save(_ snapshot: AgentsSnapshot) {
    guard let url else {
      memory = snapshot
      return
    }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try IrisJSON.makeEncoder().encode(snapshot).write(to: url, options: .atomic)
    } catch {
      Self.logger.error("agents snapshot not saved: \(String(describing: error), privacy: .public)")
    }
  }

  func clear() {
    memory = nil
    if let url { try? FileManager.default.removeItem(at: url) }
  }
}
