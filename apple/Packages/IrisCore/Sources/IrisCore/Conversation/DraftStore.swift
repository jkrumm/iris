import Foundation

/// What was typed and not sent, per server and place: a new memo, or a conversation. One JSON file, written shortly after the
/// last change and at once on ``flush()``. While the file cannot be read (a locked phone) nothing is written; the next access
/// reads it again and merges it under what was typed meanwhile.
@MainActor
public final class DraftStore {
  /// A place a draft belongs to. A conversation is its thread id, or its first memo's id while it has no thread.
  public enum Place: Hashable, Sendable {
    case newMemo
    case conversation(String)
  }

  public struct Draft: Equatable, Sendable {
    public var text: String
    /// The preset picked for it; `nil`: none.
    public var preset: String?

    public init(text: String, preset: String? = nil) {
      self.text = text
      self.preset = preset
    }
  }

  struct Entry: Codable, Sendable {
    var server: String
    /// `nil`: the new memo.
    var conversation: String?
    var text: String
    var preset: String?
    var savedAt: Date
  }

  private struct Key: Hashable {
    var server: String
    var place: Place
  }

  /// A draft older than this is dropped when the file is read.
  private static let lifetime: TimeInterval = 30 * 24 * 60 * 60

  private let file: DurableFile<[Entry]>?
  private let now: () -> Date
  private let delay: Duration
  private var entries: [Key: Entry] = [:]
  /// Removed before the file could be read: the file must not bring them back.
  private var removed: Set<Key> = []
  private var isLoaded: Bool
  private var isDirty = false
  private var pendingWrite: Task<Void, Never>?

  /// - Parameter url: `nil` keeps the drafts in memory (fakes and tests).
  public init(
    url: URL? = nil, options: Data.WritingOptions = .atomic, delay: Duration = .milliseconds(500),
    now: @escaping () -> Date = { Date() },
    onProblem: @escaping @Sendable (_ store: String, _ problem: DurableFileProblem) -> Void = { _, _ in }
  ) {
    file = url.map { DurableFile(url: $0, name: "drafts", options: options, onProblem: onProblem) }
    isLoaded = url == nil
    self.delay = delay
    self.now = now
  }

  /// The draft of the first of `places` that has one.
  public func draft(server: String?, places: [Place]) -> Draft? {
    load()
    for place in places {
      if let entry = entries[Key(server: server ?? "", place: place)] {
        return Draft(text: entry.text, preset: entry.preset)
      }
    }
    return nil
  }

  /// Keeps `draft` at `place`; a blank text removes what was there.
  public func save(_ draft: Draft, server: String?, place: Place) {
    guard !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      remove(server: server, places: [place])
      return
    }
    load()
    let key = Key(server: server ?? "", place: place)
    var conversation: String?
    if case .conversation(let id) = place { conversation = id }
    entries[key] = Entry(
      server: key.server, conversation: conversation, text: draft.text, preset: draft.preset, savedAt: now())
    removed.remove(key)
    scheduleWrite()
  }

  public func remove(server: String?, places: [Place]) {
    load()
    var changed = false
    for place in places {
      let key = Key(server: server ?? "", place: place)
      if entries.removeValue(forKey: key) != nil { changed = true }
      if !isLoaded {
        removed.insert(key)
        changed = true
      }
    }
    if changed { scheduleWrite() }
  }

  /// Drops the drafts of a deleted row and writes at once, so a kill cannot bring them back. A deleted conversation takes
  /// its thread's and its first memo's place.
  public func remove(deleted memo: Memo, scope: MemoScope, server: String?) {
    let ids = scope == .thread ? [memo.threadId, memo.id].compactMap { $0 } : [memo.id]
    remove(server: server, places: ids.map(Place.conversation))
    flush()
  }

  /// Writes what changed now (the app leaves the screen).
  public func flush() {
    pendingWrite?.cancel()
    pendingWrite = nil
    write()
  }

  private func scheduleWrite() {
    guard file != nil else { return }
    isDirty = true
    pendingWrite?.cancel()
    pendingWrite = Task { [weak self, delay] in
      guard (try? await Task.sleep(for: delay)) != nil else { return }
      self?.write()
    }
  }

  private func write() {
    load()
    guard isDirty, isLoaded, let file else { return }
    // The file reports a failure itself; the change stays and goes out with the next write.
    // swiftlint:disable:next silent_write - DurableFile reports a failed write itself
    guard (try? file.save(Array(entries.values))) != nil else { return }
    isDirty = false
  }

  private func load() {
    guard !isLoaded, let file else { return }
    let stored: [Entry]
    do {
      stored = try file.load() ?? []
    } catch {
      // Reported by the file; read again on the next access.
      return
    }
    isLoaded = true
    let oldest = now().addingTimeInterval(-Self.lifetime)
    for entry in stored where entry.savedAt >= oldest {
      let key = Key(server: entry.server, place: entry.conversation.map(Place.conversation) ?? .newMemo)
      if entries[key] == nil, !removed.contains(key) { entries[key] = entry }
    }
    removed = []
  }
}
