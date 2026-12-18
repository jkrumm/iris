import IrisCore
import IrisUI

/// The "View" group of the filter sheet. One is active at a time; tapping it again clears it.
enum QuickFilter: CaseIterable, Hashable {
  case favorites
  case threads
  case archived
}

/// The switch at the top of History: which kind of memo the list is about. A search ignores it and covers both.
nonisolated enum HistoryScope: String, CaseIterable, Hashable, Sendable {
  case chats
  case transcripts
  case all

  var title: String {
    switch self {
    case .chats: String(localized: "Chats", comment: "History switch: the conversations")
    case .transcripts: String(localized: "Transcripts", comment: "History switch: the transcript-only memos")
    case .all: String(localized: "All", comment: "History switch: every memo")
    }
  }

  /// The side of the transcript-only memos the server list keeps; `nil` keeps both.
  var transcripts: ListMemosQuery.Transcripts? {
    switch self {
    case .chats: .exclude
    case .transcripts: .only
    case .all: nil
    }
  }

  /// A memo the client already holds belongs to the scope (the server's `transcripts` filter, for an SSE update or a flag change).
  func includes(_ memo: Memo) -> Bool {
    switch self {
    case .chats: memo.mode != .transcribe
    case .transcripts: memo.mode == .transcribe
    case .all: true
    }
  }
}

/// Everything that narrows the History list: a quick filter, a memo kind, a state and the search
/// text. They combine; `query(cursor:)` is the one place that turns them into `GET /v1/memos` parameters.
struct HistoryFilters: Hashable {
  static let pageSize = 50

  private(set) var quick: QuickFilter?
  /// The memo kind the list is narrowed to (Hermes' free-form label, compared case-insensitively).
  private(set) var kind: String?
  private(set) var state: MemoState?
  /// Narrows to the memos in a thread besides the Threads filter: the Mac sidebar's Threads. Never set on the iPhone.
  private(set) var thread = false
  /// Narrows to the conversations filed in this topic (a topic id). Not a filter of the sheet: it is the topic's own screen (the
  /// iPhone) or the sidebar's topic (the Mac), so it is not counted in `activeFilterCount`. A topic lists chats and transcripts alike.
  private(set) var topic: String?
  var searchText = ""
  /// Which kind of memo the list shows. Not a filter of the sheet: it is History's switch, so it is not counted in `activeFilterCount`.
  var scope = HistoryScope.all

  /// The scope the list reads: a search always covers everything.
  var effectiveScope: HistoryScope { isSearching || topic != nil ? .all : scope }

  /// How many filters of the sheet are on (quick filter, kind, state), for the badge on the filter button.
  var activeFilterCount: Int { (quick == nil ? 0 : 1) + (kind == nil ? 0 : 1) + (state == nil ? 0 : 1) }

  var isFiltering: Bool { activeFilterCount > 0 || thread || trimmedSearch != nil }

  /// A search is active: a conversation is found by any of its turns and listed once.
  var isSearching: Bool { trimmedSearch != nil }

  /// The server alone can decide membership: a thread and `q` are not on the wire memo.
  var needsServerMatching: Bool { quick == .threads || thread || trimmedSearch != nil }

  private var trimmedSearch: String? {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  mutating func toggle(_ filter: QuickFilter) {
    quick = quick == filter ? nil : filter
  }

  mutating func setThread(_ narrowed: Bool) {
    thread = narrowed
  }

  /// Opens a topic (`nil` closes it): the list holds only what is filed there.
  mutating func setTopic(_ id: String?) {
    topic = id
  }

  mutating func toggleKind(_ newKind: String) {
    kind = isSelected(kind: newKind) ? nil : newKind
  }

  func isSelected(kind candidate: String) -> Bool {
    kind.map(KindPalette.normalized) == KindPalette.normalized(candidate)
  }

  mutating func toggleState(_ newState: MemoState) {
    state = state == newState ? nil : newState
  }

  /// Clears the sheet's filters (quick filter, kind, state); the search stays.
  mutating func resetFilters() {
    quick = nil
    kind = nil
    state = nil
  }

  mutating func clear() {
    self = HistoryFilters()
  }

  func query(cursor: String? = nil) -> ListMemosQuery {
    ListMemosQuery(
      limit: Self.pageSize, cursor: cursor, q: trimmedSearch, state: state,
      favorite: quick == .favorites, archived: quick == .archived, kind: kind, thread: quick == .threads || thread,
      collapse: true, transcripts: effectiveScope.transcripts, topic: topic)
  }

  /// The flag, kind and state half of the filter, for a memo the client already holds (an SSE update, an
  /// optimistic flag change). It cannot tell `q` or a thread; see `needsServerMatching`.
  func matches(_ memo: Memo) -> Bool {
    guard !memo.isDeleted, memo.archived == (quick == .archived), effectiveScope.includes(memo) else { return false }
    if let topic, memo.topicId != topic { return false }
    if quick == .favorites, !memo.favorite { return false }
    if let kind, memo.kind.map(KindPalette.normalized) != KindPalette.normalized(kind) { return false }
    if let state, memo.state != state { return false }
    return true
  }

  // MARK: Kinds

  /// The distinct kinds of `memos` (case-insensitive, lower-cased), most frequent first, then by name; at most `limit`.
  /// The selected kind is always in the answer, even when it is not in `memos` (the list is narrowed to it, or it dropped out).
  func kinds(in memos: [Memo], limit: Int? = nil) -> [String] {
    var counts: [String: Int] = [:]
    for memo in memos where memo.hasKind {
      guard let kind = memo.kind.map(KindPalette.normalized) else { continue }
      counts[kind, default: 0] += 1
    }
    var ranked = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    if let limit { ranked = Array(ranked.prefix(limit)) }
    guard let selected = kind.map(KindPalette.normalized), !ranked.contains(selected) else { return ranked }
    if let limit, ranked.count >= limit { ranked.removeLast() }
    return ranked + [selected]
  }
}

extension QuickFilter {
  var title: String {
    switch self {
    case .favorites: String(localized: "Favorites", comment: "Quick filter chip")
    case .threads: String(localized: "Threads", comment: "Quick filter chip")
    case .archived: String(localized: "Archived", comment: "Quick filter chip")
    }
  }

  var systemImage: String {
    switch self {
    case .favorites: "star"
    case .threads: "bubble.left"
    case .archived: "archivebox"
    }
  }

  var identifier: String {
    switch self {
    case .favorites: "favorites"
    case .threads: "threads"
    case .archived: "archived"
    }
  }
}
