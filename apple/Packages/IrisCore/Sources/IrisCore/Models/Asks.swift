import Foundation

/// Where an ask stands (`asks.*` contracts). Only an `open` ask takes an answer.
public enum AskState: String, Codable, Hashable, Sendable {
  case open, answered, lapsed, withdrawn
}

/// How an ask came to be: an agent's `POST /v1/asks` (`api`) or a question in a Hermes reply (`reply`, which also names its memo and thread).
public enum AskOrigin: String, Codable, Hashable, Sendable {
  case api, reply
}

/// Whether an answer may, must or cannot carry free text.
public enum AskTextMode: String, Codable, Hashable, Sendable {
  case off = "none"
  case allowed = "optional"
  case required
}

/// The tone the sender gives its outcome line.
public enum AskOutcomeTone: String, Codable, Hashable, Sendable {
  case neutral, info, success, warning, danger
}

public struct AskOption: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var label: String
  public var detail: String?
  public var recommended: Bool
  public var destructive: Bool

  public init(id: String, label: String, detail: String? = nil, recommended: Bool = false, destructive: Bool = false) {
    self.id = id
    self.label = label
    self.detail = detail
    self.recommended = recommended
    self.destructive = destructive
  }

  private enum CodingKeys: String, CodingKey {
    case id, label, detail, recommended, destructive
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(label, forKey: .label)
    try container.encode(detail, forKey: .detail)
    try container.encode(recommended, forKey: .recommended)
    try container.encode(destructive, forKey: .destructive)
  }
}

/// What the server does when nobody answers by `at`: it takes `option`.
public struct AskFallback: Codable, Hashable, Sendable {
  public var option: String
  public var at: Date

  public init(option: String, at: Date) {
    self.option = option
    self.at = at
  }
}

/// The answer that stands: an option, free text or both, from the device that sent it.
public struct AskAnswer: Codable, Hashable, Sendable {
  public var option: String?
  public var text: String?
  public var device: String
  public var at: Date

  public init(option: String?, text: String? = nil, device: String, at: Date) {
    self.option = option
    self.text = text
    self.device = device
    self.at = at
  }

  private enum CodingKeys: String, CodingKey {
    case option, text, device, at
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(option, forKey: .option)
    try container.encode(text, forKey: .text)
    try container.encode(device, forKey: .device)
    try container.encode(at, forKey: .at)
  }
}

/// What the sender reports once it acted on the answer.
public struct AskOutcome: Codable, Hashable, Sendable {
  public var text: String
  public var tone: AskOutcomeTone
  public var at: Date

  public init(text: String, tone: AskOutcomeTone, at: Date) {
    self.text = text
    self.tone = tone
    self.at = at
  }
}

/// A question an agent (or Hermes, in a reply) put to the owner: `GET /v1/asks`, `GET /v1/asks/:id` and the answer of a
/// `POST /v1/asks/:id/answer`.
public struct Ask: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var origin: AskOrigin
  /// Set for `origin == .reply`: the memo and thread the question came in.
  public var memoId: String?
  public var threadId: String?
  public var from: String
  public var question: String
  /// Markdown.
  public var context: String?
  public var attachment: InlineArtifact?
  public var options: [AskOption]
  public var text: AskTextMode
  public var fallback: AskFallback?
  public var expiresAt: Date?
  public var url: String?
  public var state: AskState
  public var createdAt: Date
  public var closedAt: Date?
  public var answer: AskAnswer?
  public var outcome: AskOutcome?

  public init(
    id: String, origin: AskOrigin = .api, memoId: String? = nil, threadId: String? = nil, from: String,
    question: String,
    context: String? = nil, attachment: InlineArtifact? = nil, options: [AskOption] = [], text: AskTextMode = .off,
    fallback: AskFallback? = nil, expiresAt: Date? = nil, url: String? = nil, state: AskState = .open, createdAt: Date,
    closedAt: Date? = nil, answer: AskAnswer? = nil, outcome: AskOutcome? = nil
  ) {
    self.id = id
    self.origin = origin
    self.memoId = memoId
    self.threadId = threadId
    self.from = from
    self.question = question
    self.context = context
    self.attachment = attachment
    self.options = options
    self.text = text
    self.fallback = fallback
    self.expiresAt = expiresAt
    self.url = url
    self.state = state
    self.createdAt = createdAt
    self.closedAt = closedAt
    self.answer = answer
    self.outcome = outcome
  }

  private enum CodingKeys: String, CodingKey {
    case id, origin, memoId, threadId, from, question, context, attachment, options, text, fallback, expiresAt, url,
      state
    case createdAt, closedAt, answer, outcome
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(origin, forKey: .origin)
    try container.encodeIfPresent(memoId, forKey: .memoId)
    try container.encodeIfPresent(threadId, forKey: .threadId)
    try container.encode(from, forKey: .from)
    try container.encode(question, forKey: .question)
    try container.encode(context, forKey: .context)
    try container.encode(attachment, forKey: .attachment)
    try container.encode(options, forKey: .options)
    try container.encode(text, forKey: .text)
    try container.encode(fallback, forKey: .fallback)
    try container.encode(expiresAt, forKey: .expiresAt)
    try container.encode(url, forKey: .url)
    try container.encode(state, forKey: .state)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(closedAt, forKey: .closedAt)
    try container.encode(answer, forKey: .answer)
    try container.encode(outcome, forKey: .outcome)
  }

  /// The option with this id.
  public func option(id: String) -> AskOption? {
    options.first { $0.id == id }
  }
}

/// `GET /v1/asks`.
public struct AskList: Codable, Hashable, Sendable {
  public var items: [Ask]

  public init(items: [Ask]) {
    self.items = items
  }
}

/// `GET /v1/asks` query.
public struct ListAsksQuery: Codable, Hashable, Sendable {
  public var state: AskState?

  public init(state: AskState? = nil) {
    self.state = state
  }

  public var queryItems: [URLQueryItem] {
    state.map { [URLQueryItem(name: "state", value: $0.rawValue)] } ?? []
  }
}

/// `POST /v1/asks/:id/answer`: the chosen option, free text or both (what the ask's `text` mode allows).
public struct AnswerAskRequest: Codable, Hashable, Sendable {
  public var option: String?
  public var text: String?

  public init(option: String? = nil, text: String? = nil) {
    self.option = option
    self.text = text
  }
}

/// The 409 body of an answer or withdraw: the ask as it stands (`error.ask-closed`).
public struct AskClosedBody: Codable, Hashable, Sendable {
  public var error: APIErrorCode
  public var message: String
  public var ask: Ask

  public init(error: APIErrorCode = .conflict, message: String, ask: Ask) {
    self.error = error
    self.message = message
    self.ask = ask
  }
}

/// Payload of `ask.updated`: the ask changed state (answered, lapsed, withdrawn) or gained an outcome. A client refetches the ask.
public struct AskEvent: Codable, Hashable, Sendable {
  public var id: String
  public var state: AskState

  public init(id: String, state: AskState) {
    self.id = id
    self.state = state
  }
}
