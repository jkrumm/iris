import CryptoKit
import Foundation

/// A shared item's memo, written down before its first request: the id, the time and the words it was sent with. A sheet that is
/// killed mid-send and opened again on the same pictures or link finds it, so the memo keeps one id (the server creates by id, so a
/// retry is the same memo) and the text the user typed is still there.
public struct PendingShare: Codable, Hashable, Sendable {
  public var id: String
  /// Whole seconds: the record is stored as JSON, and the server compares the time of a memo it already has.
  public var startedAt: Date
  /// What was shared (see `ShareModel/fingerprint`): a record belongs to the same pictures and link only.
  public var fingerprint: String
  public var text: String
  public var preset: String?
  /// The body of the last request (text, link, preset, pictures), so a retry with another body gets a new id instead of a 409.
  public var attempted: String?

  public init(
    id: String, startedAt: Date, fingerprint: String, text: String = "", preset: String? = nil, attempted: String? = nil
  ) {
    self.id = id
    self.startedAt = startedAt
    self.fingerprint = fingerprint
    self.text = text
    self.preset = preset
    self.attempted = attempted
  }

  /// A digest of what is shared, never the content itself.
  static func fingerprint(link: URL?, pictures: [PreparedPicture]) -> String {
    var hasher = SHA256()
    hasher.update(data: Data((link?.absoluteString ?? "").utf8))
    for picture in pictures { hasher.update(data: picture.jpeg) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

/// Where the pending memo of the share sheet is kept: one record, the latest.
public protocol PendingShareStore: Sendable {
  func load() -> PendingShare?
  func save(_ pending: PendingShare)
  func clear()
}

/// A record in memory: tests and previews.
public final class InMemoryPendingShareStore: PendingShareStore, @unchecked Sendable {
  // @unchecked: every access holds `lock`.
  private let lock = NSLock()
  private var pending: PendingShare?

  public init(_ pending: PendingShare? = nil) {
    self.pending = pending
  }

  public func load() -> PendingShare? { lock.withLock { pending } }
  public func save(_ pending: PendingShare) { lock.withLock { self.pending = pending } }
  public func clear() { lock.withLock { pending = nil } }
}

/// One JSON file, in the extension's own container. The text of a memo sits in it until the server has the memo, so it is written
/// with complete file protection (readable after the first unlock, which a share sheet always follows).
public struct FilePendingShareStore: PendingShareStore {
  public let fileURL: URL

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }

  public func load() -> PendingShare? {
    guard let data = try? Data(contentsOf: fileURL) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(PendingShare.self, from: data)
  }

  public func save(_ pending: PendingShare) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(pending) else { return }
    try? FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  public func clear() {
    try? FileManager.default.removeItem(at: fileURL)
  }
}
