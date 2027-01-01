import CryptoKit
import Foundation

/// A shared item's memo, written down before its first request: the id, the time and the words it was sent with. A sheet that is
/// killed mid-send and opened again on the same pictures or link finds it, so the memo keeps one id (the server creates by id, so a
/// retry is the same memo) and the text the user typed is still there.
public struct PendingShare: Codable, Hashable, Sendable {
  public var id: String
  /// Whole seconds: the record is stored as JSON, and the server compares the time of a memo it already has.
  public var startedAt: Date
  /// What was shared (see `ShareModel/fingerprint`): a record belongs to the same shared items only.
  public var fingerprint: String
  public var text: String
  public var preset: String?
  /// The body of the last request (text, link, preset, pictures), so a retry with another body gets a new id instead of a 409.
  public var attempted: String?
  /// A recording's memo: set before it is created, so a replaced record can take the memo with it.
  public var audio: AudioProgress?

  /// How far the parts of a shared recording got.
  public struct AudioProgress: Codable, Hashable, Sendable {
    /// The parts the server has, from the first.
    public var sentParts: Int

    public init(sentParts: Int = 0) {
      self.sentParts = sentParts
    }
  }

  public init(
    id: String, startedAt: Date, fingerprint: String, text: String = "", preset: String? = nil,
    attempted: String? = nil,
    audio: AudioProgress? = nil
  ) {
    self.id = id
    self.startedAt = startedAt
    self.fingerprint = fingerprint
    self.text = text
    self.preset = preset
    self.attempted = attempted
    self.audio = audio
  }

  /// A digest of what is shared, never the content itself.
  static func fingerprint(
    link: URL?, pictures: [PreparedPicture], text: String = "", document: SharedDocument? = nil,
    audio: SharedAudio? = nil
  ) -> String {
    var hasher = SHA256()
    hasher.update(data: Data((link?.absoluteString ?? "").utf8))
    for picture in pictures { hasher.update(data: picture.jpeg) }
    if !text.isEmpty { hasher.update(data: Data("\u{1F}text\u{1F}\(text)".utf8)) }
    if let document {
      let parts = ["pdf", document.name, String(document.pageCount)] + document.pages
      hasher.update(data: Data(("\u{1F}" + parts.joined(separator: "\u{1F}")).utf8))
    }
    if let audio { hasher.update(data: Data("\u{1F}audio\u{1F}\(audio.digest)".utf8)) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

/// Where the pending memo of the share sheet is kept: one record, the latest.
public protocol PendingShareStore: Sendable {
  /// Throws while the record cannot be read, which is not the same as none.
  func load() throws -> PendingShare?
  /// Throws when the record is not kept.
  func save(_ pending: PendingShare) throws
  func clear()
}

/// A record in memory: tests and previews.
public final class InMemoryPendingShareStore: PendingShareStore, @unchecked Sendable {
  // @unchecked: every access holds `lock`.
  private let lock = NSLock()
  private var pending: PendingShare?
  private let saveError: (any Error)?

  /// - Parameter saveError: What every save fails with, as a full disk would.
  public init(_ pending: PendingShare? = nil, saveError: (any Error)? = nil) {
    self.pending = pending
    self.saveError = saveError
  }

  public func load() -> PendingShare? { lock.withLock { pending } }
  public func save(_ pending: PendingShare) throws {
    if let saveError { throw saveError }
    lock.withLock { self.pending = pending }
  }
  public func clear() { lock.withLock { pending = nil } }
}

/// One JSON file, in the extension's own container. The text of a memo sits in it until the server has the memo, so it is written
/// with complete file protection (readable after the first unlock, which a share sheet always follows).
public struct FilePendingShareStore: PendingShareStore {
  private let file: DurableFile<PendingShare>

  public init(fileURL: URL, onProblem: @escaping DurableFile<PendingShare>.OnProblem = { _, _ in }) {
    file = DurableFile(
      url: fileURL, name: "pending-share", options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication],
      makeEncoder: {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
      },
      makeDecoder: {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
      }, onProblem: onProblem)
  }

  public func load() throws -> PendingShare? { try file.load() }

  /// Reads first: a record that cannot be read now is not written over, and one that does not decode is set aside.
  public func save(_ pending: PendingShare) throws {
    _ = try file.load()
    try file.save(pending)
  }

  /// Leaves a record that cannot be read: it may be another share's words.
  public func clear() {
    guard (try? file.load()) != nil else { return }
    try? file.remove()
  }
}
