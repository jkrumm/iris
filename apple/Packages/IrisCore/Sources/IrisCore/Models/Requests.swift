import Foundation

public struct CreateMemoRequest: Codable, Hashable, Sendable {
  public var id: String
  public var mode: MemoMode
  public var startedAt: Date
  /// Continues this thread (`MemoThread.id`): the memo is delivered into its Hermes session. Omitted when `nil`;
  /// an unknown thread is a 404 and another thread on a replay a 409.
  public var threadId: String?
  /// The model preset of the memo's turn (`GET /v1/presets`); omitted when `nil`: a new memo runs on the default, a continuation
  /// keeps its conversation's. The last value sent wins until `complete`.
  public var preset: String?
  /// Files the new memo's conversation in this topic at creation (404 for an unknown topic); omitted when `nil`.
  public var topicId: String?

  public init(
    id: String, mode: MemoMode, startedAt: Date, threadId: String? = nil, preset: String? = nil, topicId: String? = nil
  ) {
    self.id = id
    self.mode = mode
    self.startedAt = startedAt
    self.threadId = threadId
    self.preset = preset
    self.topicId = topicId
  }
}

/// Body of `POST /v1/memos/text`. The server trims `text` and answers 400 when it is empty or longer than
/// `maxTextCharacters` Unicode code points (`unicodeScalars`, not Swift `Character`s) once trimmed.
public struct CreateTextMemoRequest: Codable, Hashable, Sendable {
  /// The server's limit on the trimmed text, in Unicode code points.
  public static let maxTextCharacters = 20_000
  /// The server's limit on the pictures of one memo.
  public static let maxImages = 6

  public var id: String
  public var mode: MemoMode
  public var startedAt: Date
  public var text: String
  /// As on `CreateMemoRequest`: continues this thread; omitted when `nil`.
  public var threadId: String?
  /// As on `CreateMemoRequest`.
  public var preset: String?
  /// The pictures of the memo, 0 to `maxImages` references of `POST /v1/uploads` (`UploadedImage.ref`); omitted when `nil`. The text
  /// may then be empty. Hermes modes only.
  public var images: [String]?
  /// The app's language (a BCP 47 tag), which words the line the server sends Hermes for a memo of pictures alone; omitted when `nil`.
  public var language: String?
  /// As on `CreateMemoRequest`.
  public var topicId: String?

  public init(
    id: String, mode: MemoMode, startedAt: Date, text: String, threadId: String? = nil, preset: String? = nil,
    images: [String]? = nil, language: String? = nil, topicId: String? = nil
  ) {
    self.id = id
    self.mode = mode
    self.startedAt = startedAt
    self.text = text
    self.threadId = threadId
    self.preset = preset
    self.images = images
    self.language = language
    self.topicId = topicId
  }
}

public struct CompleteMemoRequest: Codable, Hashable, Sendable {
  public var segmentCount: Int
  /// The preset the take ended with: it replaces the one `create` carried, so a pick made while recording counts. Omitted when `nil`.
  public var preset: String?
  /// The pictures of the take (`UploadedImage.ref`, at most `CreateTextMemoRequest.maxImages`); omitted when `nil`.
  public var images: [String]?

  public init(segmentCount: Int, preset: String? = nil, images: [String]? = nil) {
    self.segmentCount = segmentCount
    self.preset = preset
    self.images = images
  }
}

public struct RetryMemoRequest: Codable, Hashable, Sendable {
  public var from: MemoStep

  public init(from: MemoStep) {
    self.from = from
  }
}

public struct ActivityTokenRequest: Codable, Hashable, Sendable {
  /// The Live Activity push token, hex-encoded (at most 1024 characters).
  public var token: String

  public init(token: String) {
    self.token = token
  }
}

/// How far `PATCH`, `DELETE` and `restore` of a memo reach (`?scope=thread`): `thread` covers every live memo of the memo's
/// thread (restore: the memos deleted together with it), which is what a row of the collapsed list means. A memo with no thread is its own scope.
public enum MemoScope: Hashable, Sendable {
  case memo
  case thread

  var queryItems: [URLQueryItem] {
    self == .thread ? [URLQueryItem(name: "scope", value: "thread")] : []
  }
}

/// The wire form of `MemoScope.thread`: the query `?scope=thread`.
public struct MemoScopeQuery: Codable, Hashable, Sendable {
  public enum Scope: String, Codable, Hashable, Sendable {
    case thread
  }

  public var scope: Scope?

  public init(scope: Scope? = .thread) {
    self.scope = scope
  }
}

/// Body of `PATCH /v1/memos/:id`: the flags to change, at least one (the server answers 400 for none). A `nil` flag is
/// omitted and left as it is.
public struct SetFlagsRequest: Codable, Hashable, Sendable {
  public var done: Bool?
  public var favorite: Bool?
  public var archived: Bool?

  public init(done: Bool? = nil, favorite: Bool? = nil, archived: Bool? = nil) {
    self.done = done
    self.favorite = favorite
    self.archived = archived
  }
}

/// Query of `GET /v1/memos`. `q` searches the transcript and summary headline (case, umlaut and prefix insensitive,
/// terms ANDed, at most 200 characters); `state` filters exactly. `favorite` keeps the favorites, `archived`
/// lists only the archived memos (they are hidden otherwise), `kind` keeps the memos of that Hermes kind (exact,
/// case-insensitive), `thread` the memos that belong to a thread. The server accepts `favorite` and `archived` only as `true`, so `false` sends nothing. All combine.
public struct ListMemosQuery: Hashable, Sendable {
  /// The wire's `transcripts`: which side of the transcript-only memos a list keeps.
  public enum Transcripts: String, Codable, Hashable, Sendable {
    /// Only the transcript-only memos (mode `transcribe`).
    case only
    /// Everything else: conversations and old memos.
    case exclude
  }

  public var limit: Int?
  public var cursor: String?
  public var q: String?
  public var state: MemoState?
  public var favorite: Bool
  public var archived: Bool
  /// The memo kind to keep (e.g. "note"); the wire's `kind`.
  public var kind: String?
  /// Keeps the memos of a conversation (a continued thread, at least two memos); the wire's `thread`, only ever `true`.
  public var thread: Bool
  /// Lists each conversation once, as its newest memo (with `Memo.conversation`); the wire's `collapse=thread`.
  public var collapse: Bool
  /// Keeps only the transcripts, or everything but them; nil keeps both.
  public var transcripts: Transcripts?
  /// Keeps the memos filed in this topic (an unknown id lists nothing); the wire's `topic`.
  public var topic: String?

  public init(
    limit: Int? = nil, cursor: String? = nil, q: String? = nil,
    state: MemoState? = nil, favorite: Bool = false, archived: Bool = false, kind: String? = nil,
    thread: Bool = false, collapse: Bool = false, transcripts: Transcripts? = nil, topic: String? = nil
  ) {
    self.limit = limit
    self.cursor = cursor
    self.q = q
    self.state = state
    self.favorite = favorite
    self.archived = archived
    self.kind = kind
    self.thread = thread
    self.collapse = collapse
    self.transcripts = transcripts
    self.topic = topic
  }

  public var queryItems: [URLQueryItem] {
    var items: [URLQueryItem] = []
    if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
    if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
    if let q { items.append(URLQueryItem(name: "q", value: q)) }
    if let state { items.append(URLQueryItem(name: "state", value: state.rawValue)) }
    if favorite { items.append(URLQueryItem(name: "favorite", value: "true")) }
    if archived { items.append(URLQueryItem(name: "archived", value: "true")) }
    if let kind { items.append(URLQueryItem(name: "kind", value: kind)) }
    if thread { items.append(URLQueryItem(name: "thread", value: "true")) }
    if collapse { items.append(URLQueryItem(name: "collapse", value: "thread")) }
    if let transcripts { items.append(URLQueryItem(name: "transcripts", value: transcripts.rawValue)) }
    if let topic { items.append(URLQueryItem(name: "topic", value: topic)) }
    return items
  }
}

/// The query as the contract fixtures spell it: the values of the query string, so a flag is the string `"true"`.
extension ListMemosQuery: Codable {
  private enum CodingKeys: String, CodingKey {
    case limit, cursor, q, state, favorite, archived, kind, thread, collapse, transcripts, topic
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      limit: try container.decodeIfPresent(Int.self, forKey: .limit),
      cursor: try container.decodeIfPresent(String.self, forKey: .cursor),
      q: try container.decodeIfPresent(String.self, forKey: .q),
      state: try container.decodeIfPresent(MemoState.self, forKey: .state),
      favorite: try Self.decodeFlag(container, .favorite),
      archived: try Self.decodeFlag(container, .archived),
      kind: try container.decodeIfPresent(String.self, forKey: .kind),
      thread: try Self.decodeFlag(container, .thread),
      collapse: try Self.decodeFlag(container, .collapse, value: "thread"),
      transcripts: try container.decodeIfPresent(Transcripts.self, forKey: .transcripts),
      topic: try container.decodeIfPresent(String.self, forKey: .topic))
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(limit, forKey: .limit)
    try container.encodeIfPresent(cursor, forKey: .cursor)
    try container.encodeIfPresent(q, forKey: .q)
    try container.encodeIfPresent(state, forKey: .state)
    if favorite { try container.encode("true", forKey: .favorite) }
    if archived { try container.encode("true", forKey: .archived) }
    try container.encodeIfPresent(kind, forKey: .kind)
    if thread { try container.encode("true", forKey: .thread) }
    if collapse { try container.encode("thread", forKey: .collapse) }
    try container.encodeIfPresent(transcripts, forKey: .transcripts)
    try container.encodeIfPresent(topic, forKey: .topic)
  }

  private static func decodeFlag(
    _ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, value expected: String = "true"
  ) throws -> Bool {
    guard let value = try container.decodeIfPresent(String.self, forKey: key) else { return false }
    guard value == expected else {
      throw DecodingError.dataCorruptedError(
        forKey: key, in: container, debugDescription: "a flag filter is only ever \"\(expected)\"")
    }
    return true
  }
}

/// Query of `GET /v1/memos/:id/result`. `wait` is the long-poll budget in seconds (the server caps it).
public struct MemoResultQuery: Codable, Hashable, Sendable {
  public var wait: Double?

  public init(wait: Double? = nil) {
    self.wait = wait
  }

  public var queryItems: [URLQueryItem] {
    guard let wait else { return [] }
    return [URLQueryItem(name: "wait", value: String(wait))]
  }
}

/// Query of `GET /v1/memos/:id/speech`. `summary` speaks the triage line, `full` the whole reply; without a variant the
/// server keeps its default (the whole reply up to 600 characters, else the summary).
public struct SpeechQuery: Codable, Hashable, Sendable {
  public enum Variant: String, Codable, Hashable, Sendable {
    case summary
    case full
  }

  public var variant: Variant?

  public init(variant: Variant? = nil) {
    self.variant = variant
  }

  public var queryItems: [URLQueryItem] {
    guard let variant else { return [] }
    return [URLQueryItem(name: "variant", value: variant.rawValue)]
  }
}
