import Foundation

public enum PinKind: String, Codable, Hashable, Sendable {
  case show, markdown, html
}

/// A pin: one named, replaceable card an agent keeps current (`pins.*` contracts). A list item carries no `content`.
public struct Pin: Codable, Hashable, Sendable, Identifiable {
  public var key: String
  public var title: String
  public var from: String
  public var summary: String?
  public var tone: ShowSpec.Tone?
  public var kind: PinKind
  /// Seconds after `checkedAt` the pin counts as stale; `nil` never.
  public var staleAfter: Int?
  public var stale: Bool
  public var createdAt: Date
  public var updatedAt: Date
  public var checkedAt: Date
  public var content: InlineArtifact?

  public var id: String { key }

  public init(
    key: String, title: String, from: String, summary: String? = nil, tone: ShowSpec.Tone? = nil, kind: PinKind,
    staleAfter: Int? = nil, stale: Bool = false, createdAt: Date, updatedAt: Date, checkedAt: Date,
    content: InlineArtifact? = nil
  ) {
    self.key = key
    self.title = title
    self.from = from
    self.summary = summary
    self.tone = tone
    self.kind = kind
    self.staleAfter = staleAfter
    self.stale = stale
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.checkedAt = checkedAt
    self.content = content
  }

  private enum CodingKeys: String, CodingKey {
    case key, title, from, summary, tone, kind, staleAfter, stale, createdAt, updatedAt, checkedAt, content
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(key, forKey: .key)
    try container.encode(title, forKey: .title)
    try container.encode(from, forKey: .from)
    try container.encode(summary, forKey: .summary)
    try container.encode(tone, forKey: .tone)
    try container.encode(kind, forKey: .kind)
    try container.encode(staleAfter, forKey: .staleAfter)
    try container.encode(stale, forKey: .stale)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
    try container.encode(checkedAt, forKey: .checkedAt)
    try container.encodeIfPresent(content, forKey: .content)
  }
}

/// `GET /v1/pins`.
public struct PinList: Codable, Hashable, Sendable {
  public var items: [Pin]

  public init(items: [Pin]) {
    self.items = items
  }
}

/// Payload of `pin.updated`: the pin with this key was written or removed. A client refetches it.
public struct PinEvent: Codable, Hashable, Sendable {
  public var key: String

  public init(key: String) {
    self.key = key
  }
}
