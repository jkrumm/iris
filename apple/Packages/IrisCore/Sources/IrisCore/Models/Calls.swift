import Foundation

/// A voice call's state on the wire: it is `live` until the first end, whatever ends it.
public enum CallState: String, Codable, Hashable, Sendable {
  case live
  case ended
}

/// Why a call ended (`reason` of an ended call): `client` is the owner's hang-up, `max_duration` and `idle` are the server's caps,
/// `provider` is the voice provider ending the session.
public enum CallEndReason: String, Codable, Hashable, Sendable {
  case client
  case maxDuration = "max_duration"
  case idle
  case provider
  case sidebandLost = "sideband_lost"
  case shutdown
  case error
}

/// The language the server speaks a call in: the device's, English or German.
public enum CallLanguage: String, Codable, Hashable, Sendable {
  case de
  case en
}

/// One call as the server keeps it (`POST /v1/calls` answers it with the SDP answer, `GET /v1/calls/:id` and the end route without).
/// `conversationId` is the conversation the call continues, or the call's own id for a new one.
public struct VoiceCall: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var conversationId: String
  public var state: CallState
  public var language: CallLanguage
  public var startedAt: Date
  public var endedAt: Date?
  public var seconds: Int?
  public var reason: CallEndReason?

  public init(
    id: String, conversationId: String, state: CallState = .live, language: CallLanguage = .de, startedAt: Date,
    endedAt: Date? = nil, seconds: Int? = nil, reason: CallEndReason? = nil
  ) {
    self.id = id
    self.conversationId = conversationId
    self.state = state
    self.language = language
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.seconds = seconds
    self.reason = reason
  }

  private enum CodingKeys: String, CodingKey {
    case id, conversationId, state, language, startedAt, endedAt, seconds, reason
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(conversationId, forKey: .conversationId)
    try container.encode(state, forKey: .state)
    try container.encode(language, forKey: .language)
    try container.encode(startedAt, forKey: .startedAt)
    try container.encode(endedAt, forKey: .endedAt)
    try container.encode(seconds, forKey: .seconds)
    try container.encode(reason, forKey: .reason)
  }
}

/// The server's caps for a call: the longest it runs and how long a silence it tolerates.
public struct CallLimits: Codable, Hashable, Sendable {
  public var maxSeconds: Int
  public var idleSeconds: Int

  public init(maxSeconds: Int, idleSeconds: Int) {
    self.maxSeconds = maxSeconds
    self.idleSeconds = idleSeconds
  }
}

/// How a call's media travels when the phone sends no SDP offer: a session with no media path, for the fake server and the smoke.
public struct CallTransport: Codable, Hashable, Sendable {
  public var type: String

  public init(type: String = "websocket") {
    self.type = type
  }
}

/// `POST /v1/calls`: exactly one of `offer` (the phone's SDP offer) and `transport`. `conversationId` continues that conversation;
/// `language` is the device's (`en…` English, anything else German).
public struct StartCallRequest: Codable, Hashable, Sendable {
  public var offer: String?
  public var transport: CallTransport?
  public var conversationId: String?
  public var language: String?

  public init(
    offer: String? = nil, transport: CallTransport? = nil, conversationId: String? = nil, language: String? = nil
  ) {
    self.offer = offer
    self.transport = transport
    self.conversationId = conversationId
    self.language = language
  }

  private enum CodingKeys: String, CodingKey {
    case offer, transport, conversationId, language
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(offer, forKey: .offer)
    try container.encodeIfPresent(transport, forKey: .transport)
    try container.encodeIfPresent(conversationId, forKey: .conversationId)
    try container.encodeIfPresent(language, forKey: .language)
  }
}

/// `POST /v1/calls` answers 201 with the call's fields, the SDP `answer` (an offer's call only) and the caps.
public struct StartCallResponse: Codable, Hashable, Sendable {
  public var call: VoiceCall
  public var answer: String?
  public var limits: CallLimits

  public init(call: VoiceCall, answer: String? = nil, limits: CallLimits) {
    self.call = call
    self.answer = answer
    self.limits = limits
  }

  private enum CodingKeys: String, CodingKey {
    case answer, limits
  }

  public init(from decoder: any Decoder) throws {
    call = try VoiceCall(from: decoder)
    let container = try decoder.container(keyedBy: CodingKeys.self)
    answer = try container.decodeIfPresent(String.self, forKey: .answer)
    limits = try container.decode(CallLimits.self, forKey: .limits)
  }

  public func encode(to encoder: any Encoder) throws {
    try call.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(answer, forKey: .answer)
    try container.encode(limits, forKey: .limits)
  }
}

public enum CallSpeaker: String, Codable, Hashable, Sendable {
  /// The owner's own speech.
  case owner
  /// The voice model's.
  case voice
}

/// One run of a speaker's speech, stored when the speaker pauses or the other speaks.
public struct CallMessage: Codable, Hashable, Sendable {
  public var role: CallSpeaker
  public var content: String
  public var createdAt: Date

  public init(role: CallSpeaker, content: String, createdAt: Date) {
    self.role = role
    self.content = content
    self.createdAt = createdAt
  }
}

/// What a call cost (`cost` of `GET /v1/calls/:id`), in USD: the voice, the Hermes turns it started and both together. `complete`
/// is false while the call is live or a part is still to come; `totalUsd` is null only while it is live. With `unknownParts` above
/// zero a part will never be known and counts as zero.
public struct CallCost: Codable, Hashable, Sendable {
  public var voiceUsd: Double?
  public var hermesUsd: Double
  public var totalUsd: Double?
  public var complete: Bool
  public var turns: Int
  public var incompleteTurns: Int
  /// Parts whose cost will never be known: above zero the total is a lower bound.
  public var unknownParts: Int

  public init(
    voiceUsd: Double?, hermesUsd: Double, totalUsd: Double?, complete: Bool, turns: Int, incompleteTurns: Int,
    unknownParts: Int = 0
  ) {
    self.voiceUsd = voiceUsd
    self.hermesUsd = hermesUsd
    self.totalUsd = totalUsd
    self.complete = complete
    self.turns = turns
    self.incompleteTurns = incompleteTurns
    self.unknownParts = unknownParts
  }

  private enum CodingKeys: String, CodingKey {
    case voiceUsd, hermesUsd, totalUsd, complete, turns, incompleteTurns, unknownParts
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(voiceUsd, forKey: .voiceUsd)
    try container.encode(hermesUsd, forKey: .hermesUsd)
    try container.encode(totalUsd, forKey: .totalUsd)
    try container.encode(complete, forKey: .complete)
    try container.encode(turns, forKey: .turns)
    try container.encode(incompleteTurns, forKey: .incompleteTurns)
    try container.encode(unknownParts, forKey: .unknownParts)
  }
}

/// How long one Hermes turn's result took to be said on a call.
public struct CallAnswerTiming: Codable, Hashable, Sendable {
  public var memoId: String
  /// Nil when the result was never said.
  public var milliseconds: Int?

  public init(memoId: String, milliseconds: Int?) {
    self.memoId = memoId
    self.milliseconds = milliseconds
  }

  private enum CodingKeys: String, CodingKey {
    case memoId
    case milliseconds = "ms"
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(memoId, forKey: .memoId)
    try container.encode(milliseconds, forKey: .milliseconds)
  }
}

/// How calm and how fast an ended call was (`timing` of `GET /v1/calls/:id`): how often the voice began over the caller, the
/// milliseconds both spoke, and per Hermes turn the time from the caller's last word to the first word of the result.
public struct CallTiming: Codable, Hashable, Sendable {
  public var talkOvers: Int
  public var overlapMs: Int
  public var answers: [CallAnswerTiming]

  public init(talkOvers: Int, overlapMs: Int, answers: [CallAnswerTiming] = []) {
    self.talkOvers = talkOvers
    self.overlapMs = overlapMs
    self.answers = answers
  }
}

/// `GET /v1/calls/:id`: the call, its own speech in order, and what it cost (`cost` is absent from an older server's answer).
/// `timing` is absent while the call is live and for a call that recorded none.
public struct CallDetail: Codable, Hashable, Sendable {
  public var call: VoiceCall
  public var messages: [CallMessage]
  public var cost: CallCost?
  public var timing: CallTiming?

  public init(call: VoiceCall, messages: [CallMessage] = [], cost: CallCost? = nil, timing: CallTiming? = nil) {
    self.call = call
    self.messages = messages
    self.cost = cost
    self.timing = timing
  }
}

/// Payload of `call.updated`: a call started, stored a message, got a progress line (`activity`, in the call's language) or ended.
public struct CallEvent: Codable, Hashable, Sendable {
  public var id: String
  public var state: CallState
  public var reason: CallEndReason?
  public var activity: String?
  /// The requests Hermes has taken and not answered; `nil` from a server that does not say.
  public var tasks: Int?

  public init(
    id: String, state: CallState, reason: CallEndReason? = nil, activity: String? = nil, tasks: Int? = nil
  ) {
    self.id = id
    self.state = state
    self.reason = reason
    self.activity = activity
    self.tasks = tasks
  }

  private enum CodingKeys: String, CodingKey {
    case id, state, reason, activity, tasks
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(state, forKey: .state)
    try container.encode(reason, forKey: .reason)
    try container.encode(activity, forKey: .activity)
    try container.encodeIfPresent(tasks, forKey: .tasks)
  }
}
