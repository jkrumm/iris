import Foundation

/// One row of `GET /v1/artifacts`: a reply artifact of a live memo (asks and pins are not in this list).
public struct ArtifactItem: Codable, Hashable, Sendable, Identifiable {
  public var memoId: String
  public var threadId: String?
  public var assetId: String
  public var kind: ReplyArtifact.Kind
  /// Set on a document only.
  public var format: ReplyArtifact.Format?
  /// The artifact's own title, else the memo's headline.
  public var title: String?
  /// The title of the memo's conversation; `nil` without a thread or with an untitled one.
  public var threadTitle: String?
  /// The memo's.
  public var createdAt: Date
  public var favorite: Bool

  public var id: String { "\(memoId)/\(assetId)" }

  public init(
    memoId: String, threadId: String? = nil, assetId: String, kind: ReplyArtifact.Kind,
    format: ReplyArtifact.Format? = nil, title: String? = nil, threadTitle: String? = nil, createdAt: Date,
    favorite: Bool = false
  ) {
    self.memoId = memoId
    self.threadId = threadId
    self.assetId = assetId
    self.kind = kind
    self.format = format
    self.title = title
    self.threadTitle = threadTitle
    self.createdAt = createdAt
    self.favorite = favorite
  }

  private enum CodingKeys: String, CodingKey {
    case memoId, threadId, assetId, kind, format, title, threadTitle, createdAt, favorite
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(memoId, forKey: .memoId)
    try container.encode(threadId, forKey: .threadId)
    try container.encode(assetId, forKey: .assetId)
    try container.encode(kind, forKey: .kind)
    try container.encode(format, forKey: .format)
    try container.encode(title, forKey: .title)
    try container.encode(threadTitle, forKey: .threadTitle)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(favorite, forKey: .favorite)
  }
}

/// One page of `GET /v1/artifacts`, newest memo first; `nextCursor` is `nil` on the last page.
public struct ArtifactList: Codable, Hashable, Sendable {
  public var items: [ArtifactItem]
  public var nextCursor: String?

  public init(items: [ArtifactItem], nextCursor: String? = nil) {
    self.items = items
    self.nextCursor = nextCursor
  }

  private enum CodingKeys: String, CodingKey {
    case items, nextCursor
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(items, forKey: .items)
    try container.encode(nextCursor, forKey: .nextCursor)
  }
}

/// `GET /v1/artifacts` query.
public struct ListArtifactsQuery: Codable, Hashable, Sendable {
  public var limit: Int?
  public var cursor: String?
  /// Case-insensitive substring of the title or the memo's headline.
  public var q: String?

  public init(limit: Int? = nil, cursor: String? = nil, q: String? = nil) {
    self.limit = limit
    self.cursor = cursor
    self.q = q
  }

  public var queryItems: [URLQueryItem] {
    var items: [URLQueryItem] = []
    if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
    if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
    if let q, !q.isEmpty { items.append(URLQueryItem(name: "q", value: q)) }
    return items
  }
}
