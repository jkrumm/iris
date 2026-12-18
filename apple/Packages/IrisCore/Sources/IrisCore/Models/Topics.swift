import Foundation

/// A named folder for conversations (`GET /v1/topics`): a trip, a house project. A conversation, or a transcript with no thread, is in at
/// most one topic. `count` is the conversations with a live memo in it; `lastActivityAt` the newest memo among them, `nil` while empty.
public struct Topic: Codable, Hashable, Sendable, Identifiable {
  /// The server's limit on the topics a server holds.
  public static let maxCount = 40
  /// The server's limit on a name, in characters, after trimming.
  public static let maxNameLength = 40
  /// What a topic created without an emoji shows.
  public static let defaultEmoji = "📁"

  public var id: String
  public var name: String
  public var emoji: String
  public var order: Int
  public var count: Int
  public var lastActivityAt: Date?

  public init(
    id: String, name: String, emoji: String = Topic.defaultEmoji, order: Int = 0, count: Int = 0,
    lastActivityAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.emoji = emoji
    self.order = order
    self.count = count
    self.lastActivityAt = lastActivityAt
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, emoji, order, count, lastActivityAt
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(emoji, forKey: .emoji)
    try container.encode(order, forKey: .order)
    try container.encode(count, forKey: .count)
    try container.encode(lastActivityAt, forKey: .lastActivityAt)
  }
}

/// `GET /v1/topics`: every topic by `order`, then creation.
public struct TopicList: Codable, Hashable, Sendable {
  public var items: [Topic]

  public init(items: [Topic]) {
    self.items = items
  }
}

/// Body of `POST /v1/topics`. `emoji` and `order` are omitted when `nil`: the server takes the folder emoji and puts the topic last.
public struct CreateTopicRequest: Codable, Hashable, Sendable {
  public var name: String
  public var emoji: String?
  public var order: Int?

  public init(name: String, emoji: String? = nil, order: Int? = nil) {
    self.name = name
    self.emoji = emoji
    self.order = order
  }
}

/// Body of `PATCH /v1/topics/:id`: the fields to change, at least one.
public struct UpdateTopicRequest: Codable, Hashable, Sendable {
  public var name: String?
  public var emoji: String?
  public var order: Int?

  public init(name: String? = nil, emoji: String? = nil, order: Int? = nil) {
    self.name = name
    self.emoji = emoji
    self.order = order
  }
}

/// The topics a list of rows is laid out with: the lookup a row makes for its emoji, the order the chips and the sidebar show.
public struct TopicIndex: Hashable, Sendable {
  public private(set) var topics: [Topic]
  private let byID: [String: Topic]

  public init(_ topics: [Topic] = []) {
    self.topics = topics
    byID = Dictionary(topics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  public var isEmpty: Bool { topics.isEmpty }

  public func topic(id: String?) -> Topic? { id.flatMap { byID[$0] } }

  /// The topic a memo is filed in, if the list knows it.
  public func topic(of memo: Memo) -> Topic? { topic(id: memo.topicId) }

  /// The topic the server suggests for a memo's conversation, while it is in none.
  public func suggestion(for memo: Memo) -> Topic? {
    guard memo.topicId == nil else { return nil }
    return topic(id: memo.suggestedTopic)
  }

  /// The chips' order: the topic with the newest activity first, an empty one after the others in the server's order.
  public var byActivity: [Topic] {
    topics.enumerated().sorted { lhs, rhs in
      switch (lhs.element.lastActivityAt, rhs.element.lastActivityAt) {
      case let (left?, right?): return left != right ? left > right : lhs.offset < rhs.offset
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return lhs.offset < rhs.offset
      }
    }.map(\.element)
  }

  /// The topics whose name contains `search` (case and diacritic insensitive), in the server's order; all of them for a blank search.
  public func matching(_ search: String) -> [Topic] {
    let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return topics }
    return topics.filter { $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
  }

  /// A topic already holding this name (case-insensitive), which the server would refuse a second time with a 409.
  public func topic(named name: String) -> Topic? {
    let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return topics.first { $0.name.compare(wanted, options: .caseInsensitive) == .orderedSame }
  }

  /// A topic can still be created: the server holds at most `Topic.maxCount`.
  public var canCreate: Bool { topics.count < Topic.maxCount }
}

/// The emoji a new topic gets from its name: the first keyword the name contains, else the folder. The owner can change it.
public enum TopicEmoji {
  /// Keyword (lowercased) to emoji; German and English. The first entry whose keyword is part of the name wins.
  private static let keywords: [(String, String)] = [
    ("japan", "🗾"), ("reise", "✈️"), ("urlaub", "🏖️"), ("trip", "✈️"), ("travel", "✈️"), ("flug", "✈️"), ("holiday", "🏖️"),
    ("vacation", "🏖️"), ("lissabon", "🧳"), ("lisbon", "🧳"), ("haus", "🏠"), ("house", "🏠"), ("wohnung", "🏠"),
    ("umbau", "🔨"), ("renov", "🔨"), ("garten", "🌱"), ("garden", "🌱"), ("auto", "🚗"), ("car", "🚗"),
    ("steuer", "🧾"), ("tax", "🧾"), ("finanz", "💶"), ("finance", "💶"), ("geld", "💶"), ("budget", "💶"),
    ("arbeit", "💼"), ("work", "💼"), ("job", "💼"), ("projekt", "📌"), ("project", "📌"),
    ("gesundheit", "🩺"), ("health", "🩺"), ("arzt", "🩺"), ("sport", "🏃"), ("fitness", "🏃"),
    ("koch", "🍳"), ("rezept", "🍳"), ("recipe", "🍳"), ("cook", "🍳"), ("essen", "🍽️"), ("food", "🍽️"),
    ("spiel", "🎮"), ("game", "🎮"), ("musik", "🎵"), ("music", "🎵"), ("buch", "📚"), ("book", "📚"),
    ("lern", "🎓"), ("study", "🎓"), ("uni", "🎓"), ("idee", "💡"), ("idea", "💡"), ("code", "💻"),
    ("geschenk", "🎁"), ("gift", "🎁"), ("party", "🎉"), ("hochzeit", "💍"), ("wedding", "💍"),
    ("kind", "🧒"), ("familie", "👪"), ("family", "👪"), ("hund", "🐕"), ("dog", "🐕"), ("katze", "🐈"), ("cat", "🐈"),
  ]

  /// The emoji for a topic called `name`.
  public static func suggest(for name: String) -> String {
    let lowered = name.lowercased()
    return keywords.first { lowered.contains($0.0) }?.1 ?? Topic.defaultEmoji
  }

  /// `text` holds exactly one emoji (one grapheme with a pictographic scalar), which is all the server accepts.
  public static func isSingleEmoji(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count == 1 else { return false }
    // A digit or a "#" is an emoji base too; a picture starts above Latin-1 or presents itself as one.
    return trimmed.unicodeScalars.contains {
      $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF)
    }
  }
}
