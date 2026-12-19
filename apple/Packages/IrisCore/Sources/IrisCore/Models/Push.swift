import Foundation

/// The `aps.content-state` of a Live Activity update or end push. The server never sends `inputName`, `timerStart` or
/// `timerFrozenAt` (the device knows them), so the client declares them optional; they are omitted when `nil`. `routeChip` and
/// `headline` are omitted, not `null`, while unknown.
public struct LiveActivityContentState: Codable, Hashable, Sendable {
  public var phase: LiveActivityPhase
  public var routeChip: String?
  public var headline: String?
  public var hasReply: Bool
  public var inputName: String?
  /// Device-side only: the instant the timer counts from (the take's start moved forward by what was paused).
  public var timerStart: Date?
  /// Device-side only: where the timer stands still (paused or failed take); `nil` while it runs.
  public var timerFrozenAt: Date?

  public init(
    phase: LiveActivityPhase,
    routeChip: String? = nil,
    headline: String? = nil,
    hasReply: Bool,
    inputName: String? = nil,
    timerStart: Date? = nil,
    timerFrozenAt: Date? = nil
  ) {
    self.phase = phase
    self.routeChip = routeChip
    self.headline = headline
    self.hasReply = hasReply
    self.inputName = inputName
    self.timerStart = timerStart
    self.timerFrozenAt = timerFrozenAt
  }
}

/// A new ask or its one reminder. `aps.alert` is the sender's name and the question; `ask` carries the options its actions offer.
/// `ask.id` is also the collapse id, so a reminder replaces the banner.
public struct PushAsk: Codable, Hashable, Sendable {
  public struct Aps: Codable, Hashable, Sendable {
    public struct Alert: Codable, Hashable, Sendable {
      public var title: String
      public var body: String
    }

    public var alert: Alert
    public var badge: Int
    public var sound: String
    public var category: String
    public var threadID: String

    private enum CodingKeys: String, CodingKey {
      case alert
      case badge
      case sound
      case category
      case threadID = "thread-id"
    }
  }

  public struct AskBody: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
      public var id: String
      public var label: String
      public var destructive: Bool
    }

    public var id: String
    public var options: [Option]
    public var text: String
  }

  public var aps: Aps
  public var ask: AskBody
}

/// An ask no longer open (answered, lapsed or withdrawn): a silent background push that names it and carries the new badge.
public struct PushAskClosed: Codable, Hashable, Sendable {
  public struct Aps: Codable, Hashable, Sendable {
    public var contentAvailable: Int
    public var badge: Int

    private enum CodingKeys: String, CodingKey {
      case contentAvailable = "content-available"
      case badge
    }
  }

  public var aps: Aps
  public var askClosed: String
}

/// The whole alert push body. `memo` is the id the app opens on tap.
public struct PushAlert: Codable, Hashable, Sendable {
  public struct Aps: Codable, Hashable, Sendable {
    public struct Alert: Codable, Hashable, Sendable {
      public var title: String
      public var body: String

      public init(title: String, body: String) {
        self.title = title
        self.body = body
      }
    }

    public var alert: Alert
    public var mutableContent: Int
    public var category: String
    public var threadID: String
    public var sound: String

    public init(alert: Alert, mutableContent: Int = 1, category: String, threadID: String, sound: String) {
      self.alert = alert
      self.mutableContent = mutableContent
      self.category = category
      self.threadID = threadID
      self.sound = sound
    }

    private enum CodingKeys: String, CodingKey {
      case alert
      case mutableContent = "mutable-content"
      case category
      case threadID = "thread-id"
      case sound
    }
  }

  public var aps: Aps
  public var memo: String
  /// The conversation of a post's alert; absent on a finished memo's.
  public var thread: String?

  public init(aps: Aps, memo: String, thread: String? = nil) {
    self.aps = aps
    self.memo = memo
    self.thread = thread
  }
}
