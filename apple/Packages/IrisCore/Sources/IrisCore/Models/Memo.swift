import Foundation

/// The `{headline, detail, spoken}` triage result.
public struct MemoSummary: Codable, Hashable, Sendable {
  public var headline: String
  public var detail: String
  public var spoken: String

  public init(headline: String, detail: String, spoken: String) {
    self.headline = headline
    self.detail = detail
    self.spoken = spoken
  }
}

/// The server-rendered files of one value per colour scheme: asset ids for `GET /v1/memos/:id/assets/:assetId`.
public struct SchemeAssets: Codable, Hashable, Sendable {
  public var light: String
  public var dark: String

  public init(light: String, dark: String) {
    self.light = light
    self.dark = dark
  }
}

/// A ```mermaid fence of a reply that the server rendered. `index` counts the reply's mermaid fences from zero in document
/// order, so a fence that did not render leaves a gap and stays a code block. `width` and `height` are points; the PNGs are
/// drawn at twice that (capped at 4096 px on the long edge). An asset id is never reused, so a fetched file can be cached for good.
public struct ReplyBlock: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case mermaid
  }

  public var index: Int
  public var kind: Kind
  public var width: Int
  public var height: Int
  public var svg: SchemeAssets
  public var png: SchemeAssets

  public init(index: Int, kind: Kind = .mermaid, width: Int, height: Int, svg: SchemeAssets, png: SchemeAssets) {
    self.index = index
    self.kind = kind
    self.width = width
    self.height = height
    self.svg = svg
    self.png = png
  }
}

/// A typed artifact of a reply: an `iris-show` spec (JSON) or an `iris-doc` document, fetched from
/// `GET /v1/memos/:id/assets/:assetId`. `index` counts the reply's fences of the same kind from zero; `title` and
/// `format` are omitted on the wire when unknown (`format` is only set on a document).
public struct ReplyArtifact: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case show
    case doc
  }

  public enum Format: String, Codable, Hashable, Sendable {
    case markdown
    case html
  }

  public var index: Int
  public var kind: Kind
  public var title: String?
  public var format: Format?
  public var assetId: String
  public var bytes: Int

  public init(index: Int, kind: Kind, title: String? = nil, format: Format? = nil, assetId: String, bytes: Int) {
    self.index = index
    self.kind = kind
    self.title = title
    self.format = format
    self.assetId = assetId
    self.bytes = bytes
  }
}

/// What a collapsed history row says about the conversation it stands for (`GET /v1/memos?collapse=thread`): the row is the
/// conversation's newest memo. `id` is its first live memo, which opening shows the whole conversation of and which stays the
/// row's identity when a reply makes another memo the newest; `title` is the first turn's headline; `turns` counts the live memos.
public struct MemoConversation: Codable, Hashable, Sendable {
  public var id: String
  public var title: String
  public var turns: Int
  /// The posts after the read mark; omitted (never `0`) when there is none.
  public var unread: Int?

  public init(id: String, title: String, turns: Int, unread: Int? = nil) {
    self.id = id
    self.title = title
    self.turns = turns
    self.unread = unread
  }
}

/// Which ask a reply holds: `index` is the fence's position among the reply's `iris-ask` fences (only the first counts, so 0).
public struct ReplyAskRef: Codable, Hashable, Sendable {
  public var askId: String
  public var index: Int

  public init(askId: String, index: Int = 0) {
    self.askId = askId
    self.index = index
  }
}

/// One picture of a memo (`GET /v1/memos/:id/images/:index` serves it): its place in the list and the size of the stored copy.
public struct MemoImage: Codable, Hashable, Sendable {
  public var index: Int
  public var width: Int
  public var height: Int

  public init(index: Int, width: Int, height: Int) {
    self.index = index
    self.width = width
    self.height = height
  }
}

/// The line of a chat elsewhere that a post came from (`POST /v1/posts` `chat`): the chat's number and title, the message's
/// number in it and the address that opens it.
public struct MemoChat: Codable, Hashable, Sendable {
  public var number: Int
  public var message: Int
  public var title: String
  public var url: String

  public init(number: Int, message: Int, title: String, url: String) {
    self.number = number
    self.message = message
    self.title = title
    self.url = url
  }
}

extension Collection where Element == Memo {
  /// Per chat the posts came from, the highest message among them: what reading these memos marks as read there.
  public var chatReadMarks: [Int: Int] {
    reduce(into: [:]) { marks, memo in
      guard let chat = memo.chat else { return }
      marks[chat.number] = Swift.max(marks[chat.number] ?? 0, chat.message)
    }
  }
}

/// A memo as returned by create, complete, retry, result and list. Every key is always present on the
/// wire, unset ones as explicit `null`, which `encode(to:)` reproduces; the exceptions are `threadId`, `typed`, `images`, `replyBlocks`, `replyArtifacts`, `replyAsk`, `deletedAt` and `purgeAt`, which are omitted when `nil` / `false` / empty (and `conversation`, present only on an item of a collapsed list).
public struct Memo: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var mode: MemoMode
  public var device: String
  public var startedAt: Date
  public var state: MemoState
  public var failedStep: MemoStep?
  public var error: String?
  public var segmentCount: Int?
  public var audioSeconds: Double?
  public var transcript: String?
  public var route: String?
  public var destinationRef: String?
  public var replyText: String?
  /// The sender's shown name, on a post only (`POST /v1/posts`): an agent's message, whose body is `replyText`.
  public var from: String?
  /// `true` only on a post sent quiet: no banner is shown for it.
  public var quiet: Bool?
  /// The chat line a post came from; omitted on the wire for a post without one and every other memo.
  public var chat: MemoChat?
  /// The factory chat the memo is for instead of Hermes; omitted otherwise.
  public var to: MemoReceiver?
  /// The reply's Mermaid blocks that the server rendered (SVG and PNG, light and dark); empty when there are none, never
  /// `null` on the wire, omitted then. A block that failed to render is absent and stays a code block in `replyText`.
  public var replyBlocks: [ReplyBlock]
  /// The reply's valid `iris-show` / `iris-doc` fences; empty when there are none, omitted then. An invalid fence is absent and stays a code block.
  public var replyArtifacts: [ReplyArtifact]
  /// The ask the reply holds as an `iris-ask` fence; omitted when it holds none. It stays once the ask is closed.
  public var replyAsk: ReplyAskRef?
  public var summary: MemoSummary?
  /// What the speaker said or asked (at most 240 characters, the transcript's language); the server writes it only for a transcript over 400 characters, `null` otherwise and on memos from before it existed.
  public var transcriptGist: String?
  /// The Hermes session (chat or not) the memo belongs to: set as its `act` turn starts, or at creation for a memo that continues
  /// a thread (`CreateMemoRequest.threadId`); omitted (never `null`) otherwise.
  public var threadId: String?
  /// The model preset (`GET /v1/presets`) the memo's turn ran on or will run on; omitted (never `null`) when the server has no presets.
  public var preset: String?
  /// Present only on an item of a collapsed list that stands for a conversation; `favorite` is then true when any turn is a favorite.
  public var conversation: MemoConversation?
  /// What the memo is (Hermes decides, e.g. "task", "note"); omitted (never `null`) when not classified.
  public var kind: String?
  /// The pictures sent with the memo, in order; empty when there are none, omitted then.
  public var images: [MemoImage]
  /// The tools Hermes ran for the memo; empty when none, never `null` on the wire, omitted then.
  public var actions: [String]
  /// What the agent did in the turn, step by step; on a memo's detail and a conversation's memos, empty (and omitted on the wire) otherwise.
  public var activity: [AgentStep]
  /// User flags (swipe actions), always on the wire. None of them changes the pipeline; `done` dims a row.
  public var done: Bool
  public var favorite: Bool
  public var archived: Bool
  /// Present only while the memo is soft-deleted: when it was deleted and when the server purges it for good. Until
  /// then `APIClient.restoreMemo(id:)` undoes the delete.
  public var deletedAt: Date?
  public var purgeAt: Date?
  public var createdAt: Date
  public var updatedAt: Date

  /// Typed instead of spoken (`POST /v1/memos/text`), the wire's `typed`: present and `true` only then. Such a
  /// memo has no recording (`GET /audio` is a 409). Read it from here, never derive it from `segmentCount`.
  public var isTyped: Bool

  /// The owner stopped the turn (`POST /v1/memos/:id/stop`), present and `true` only then: `replyText` is what had streamed by
  /// then, maybe empty.
  public var stopped: Bool

  /// Soft-deleted: awaiting the purge, restorable until `purgeAt`.
  public var isDeleted: Bool { deletedAt != nil }

  /// A live call's entry in its conversation (kind `call`). What was said are the conversation's messages: the entry has no
  /// recording of its own and no pipeline steps.
  public var isCall: Bool { kind == "call" }

  public init(
    id: String,
    mode: MemoMode,
    device: String,
    startedAt: Date,
    state: MemoState,
    failedStep: MemoStep? = nil,
    error: String? = nil,
    segmentCount: Int? = nil,
    audioSeconds: Double? = nil,
    transcript: String? = nil,
    route: String? = nil,
    destinationRef: String? = nil,
    replyText: String? = nil,
    from: String? = nil,
    quiet: Bool? = nil,
    chat: MemoChat? = nil,
    to: MemoReceiver? = nil,
    replyBlocks: [ReplyBlock] = [],
    replyArtifacts: [ReplyArtifact] = [],
    replyAsk: ReplyAskRef? = nil,
    summary: MemoSummary? = nil,
    transcriptGist: String? = nil,
    threadId: String? = nil,
    preset: String? = nil,
    conversation: MemoConversation? = nil,
    kind: String? = nil,
    images: [MemoImage] = [],
    actions: [String] = [],
    activity: [AgentStep] = [],
    isTyped: Bool = false,
    stopped: Bool = false,
    done: Bool = false,
    favorite: Bool = false,
    archived: Bool = false,
    deletedAt: Date? = nil,
    purgeAt: Date? = nil,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.mode = mode
    self.device = device
    self.startedAt = startedAt
    self.state = state
    self.failedStep = failedStep
    self.error = error
    self.segmentCount = segmentCount
    self.audioSeconds = audioSeconds
    self.transcript = transcript
    self.route = route
    self.destinationRef = destinationRef
    self.replyText = replyText
    self.from = from
    self.quiet = quiet
    self.chat = chat
    self.to = to
    self.replyBlocks = replyBlocks
    self.replyArtifacts = replyArtifacts
    self.replyAsk = replyAsk
    self.summary = summary
    self.transcriptGist = transcriptGist
    self.threadId = threadId
    self.preset = preset
    self.conversation = conversation
    self.kind = kind
    self.images = images
    self.actions = actions
    self.activity = activity
    self.isTyped = isTyped
    self.stopped = stopped
    self.done = done
    self.favorite = favorite
    self.archived = archived
    self.deletedAt = deletedAt
    self.purgeAt = purgeAt
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  private enum CodingKeys: String, CodingKey {
    case id, mode, device, startedAt, state, failedStep, error, segmentCount, audioSeconds, transcript, route
    case destinationRef, replyText, replyBlocks, replyArtifacts, replyAsk, summary, transcriptGist, threadId, createdAt,
      updatedAt, preset
    case done, favorite, archived, deletedAt, purgeAt, kind, actions, activity, conversation, images, from,
      quiet, chat, stopped, to
    case isTyped = "typed"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    mode = try container.decode(MemoMode.self, forKey: .mode)
    device = try container.decode(String.self, forKey: .device)
    startedAt = try container.decode(Date.self, forKey: .startedAt)
    state = try container.decode(MemoState.self, forKey: .state)
    failedStep = try container.decode(MemoStep?.self, forKey: .failedStep)
    error = try container.decode(String?.self, forKey: .error)
    segmentCount = try container.decode(Int?.self, forKey: .segmentCount)
    audioSeconds = try container.decode(Double?.self, forKey: .audioSeconds)
    transcript = try container.decode(String?.self, forKey: .transcript)
    route = try container.decode(String?.self, forKey: .route)
    destinationRef = try container.decode(String?.self, forKey: .destinationRef)
    replyText = try container.decode(String?.self, forKey: .replyText)
    from = try container.decodeIfPresent(String.self, forKey: .from)
    quiet = try container.decodeIfPresent(Bool.self, forKey: .quiet)
    chat = try container.decodeIfPresent(MemoChat.self, forKey: .chat)
    to = try container.decodeIfPresent(MemoReceiver.self, forKey: .to)
    replyBlocks = try container.decodeIfPresent([ReplyBlock].self, forKey: .replyBlocks) ?? []
    replyArtifacts = try container.decodeIfPresent([ReplyArtifact].self, forKey: .replyArtifacts) ?? []
    replyAsk = try container.decodeIfPresent(ReplyAskRef.self, forKey: .replyAsk)
    summary = try container.decode(MemoSummary?.self, forKey: .summary)
    transcriptGist = try container.decodeIfPresent(String.self, forKey: .transcriptGist)
    threadId = try container.decodeIfPresent(String.self, forKey: .threadId)
    preset = try container.decodeIfPresent(String.self, forKey: .preset)
    conversation = try container.decodeIfPresent(MemoConversation.self, forKey: .conversation)
    kind = try container.decodeIfPresent(String.self, forKey: .kind)
    images = try container.decodeIfPresent([MemoImage].self, forKey: .images) ?? []
    actions = try container.decodeIfPresent([String].self, forKey: .actions) ?? []
    activity = try container.decodeIfPresent([AgentStep].self, forKey: .activity) ?? []
    isTyped = try container.decodeIfPresent(Bool.self, forKey: .isTyped) ?? false
    stopped = try container.decodeIfPresent(Bool.self, forKey: .stopped) ?? false
    // Always sent by a server with flags; a missing key (an older server) reads as unset.
    done = try container.decodeIfPresent(Bool.self, forKey: .done) ?? false
    favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
    archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
    deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
    purgeAt = try container.decodeIfPresent(Date.self, forKey: .purgeAt)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(mode, forKey: .mode)
    try container.encode(device, forKey: .device)
    try container.encode(startedAt, forKey: .startedAt)
    try container.encode(state, forKey: .state)
    try container.encode(failedStep, forKey: .failedStep)
    try container.encode(error, forKey: .error)
    try container.encode(segmentCount, forKey: .segmentCount)
    try container.encode(audioSeconds, forKey: .audioSeconds)
    try container.encode(transcript, forKey: .transcript)
    try container.encode(route, forKey: .route)
    try container.encode(destinationRef, forKey: .destinationRef)
    try container.encode(replyText, forKey: .replyText)
    try container.encodeIfPresent(from, forKey: .from)
    try container.encodeIfPresent(quiet, forKey: .quiet)
    try container.encodeIfPresent(chat, forKey: .chat)
    try container.encodeIfPresent(to, forKey: .to)
    if !replyBlocks.isEmpty { try container.encode(replyBlocks, forKey: .replyBlocks) }
    if !replyArtifacts.isEmpty { try container.encode(replyArtifacts, forKey: .replyArtifacts) }
    try container.encodeIfPresent(replyAsk, forKey: .replyAsk)
    try container.encode(summary, forKey: .summary)
    try container.encode(transcriptGist, forKey: .transcriptGist)
    try container.encodeIfPresent(threadId, forKey: .threadId)
    try container.encodeIfPresent(preset, forKey: .preset)
    try container.encodeIfPresent(conversation, forKey: .conversation)
    if isTyped { try container.encode(true, forKey: .isTyped) }
    if stopped { try container.encode(true, forKey: .stopped) }
    try container.encode(done, forKey: .done)
    try container.encode(favorite, forKey: .favorite)
    try container.encode(archived, forKey: .archived)
    try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
    try container.encodeIfPresent(purgeAt, forKey: .purgeAt)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
    try container.encodeIfPresent(kind, forKey: .kind)
    if !images.isEmpty { try container.encode(images, forKey: .images) }
    if !actions.isEmpty { try container.encode(actions, forKey: .actions) }
    if !activity.isEmpty { try container.encode(activity, forKey: .activity) }
  }
}

/// One step of what the agent did in a turn: a tool it ran (`tool` is the same name as in `actions`) or, as `commentary`, a line of its
/// own between tools. `title` and `detail` are made by the server (never a path, an argument value or a secret); `ms` is how long the tool
/// ran. `state` is `started`, `done` or `failed`, kept as the server wrote it so a state added later still decodes.
public struct AgentStep: Codable, Hashable, Sendable {
  public var step: Int
  public var tool: String
  public var state: String
  public var title: String
  public var detail: String?
  public var ms: Int?

  public init(step: Int, tool: String, state: String, title: String, detail: String? = nil, ms: Int? = nil) {
    self.step = step
    self.tool = tool
    self.state = state
    self.title = title
    self.detail = detail
    self.ms = ms
  }
}

/// One row of a memo's step timeline. `usage` is open in the schema (audio seconds, token counts, ...),
/// so it stays a `JSONValue`; `nil` is JSON `null`.
public struct StepEntry: Codable, Hashable, Sendable {
  public var step: MemoStep
  public var status: StepStatus
  public var startedAt: Date
  public var finishedAt: Date?
  public var error: String?
  public var usage: JSONValue?
  public var costUsd: Double?
  /// Tries the step has used (1 unless the server retried a transient failure).
  public var attempts: Int

  public init(
    step: MemoStep,
    status: StepStatus,
    startedAt: Date,
    finishedAt: Date? = nil,
    error: String? = nil,
    usage: JSONValue? = nil,
    costUsd: Double? = nil,
    attempts: Int = 1
  ) {
    self.step = step
    self.status = status
    self.startedAt = startedAt
    self.finishedAt = finishedAt
    self.error = error
    self.usage = usage
    self.costUsd = costUsd
    self.attempts = attempts
  }

  private enum CodingKeys: String, CodingKey {
    case step, status, startedAt, finishedAt, error, usage, costUsd, attempts
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    step = try container.decode(MemoStep.self, forKey: .step)
    status = try container.decode(StepStatus.self, forKey: .status)
    startedAt = try container.decode(Date.self, forKey: .startedAt)
    finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
    error = try container.decodeIfPresent(String.self, forKey: .error)
    // `JSONValue` decodes `null` to `.null`; the model maps that to `nil`.
    let usage = try container.decodeIfPresent(JSONValue.self, forKey: .usage)
    self.usage = usage == .null ? nil : usage
    costUsd = try container.decodeIfPresent(Double.self, forKey: .costUsd)
    attempts = try container.decodeIfPresent(Int.self, forKey: .attempts) ?? 1
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(step, forKey: .step)
    try container.encode(status, forKey: .status)
    try container.encode(startedAt, forKey: .startedAt)
    try container.encode(finishedAt, forKey: .finishedAt)
    try container.encode(error, forKey: .error)
    try container.encode(usage ?? .null, forKey: .usage)
    try container.encode(costUsd, forKey: .costUsd)
    try container.encode(attempts, forKey: .attempts)
  }
}

/// `GET /v1/memos/:id`: a memo plus its step timeline. On the wire the memo's keys and `steps` share
/// one flat object.
public struct MemoDetail: Codable, Hashable, Sendable, Identifiable {
  public var memo: Memo
  public var steps: [StepEntry]
  /// The reply text streamed so far; present only while `act` has streamed visible text.
  public var partialReply: PartialReply?

  public var id: String { memo.id }

  public init(memo: Memo, steps: [StepEntry], partialReply: PartialReply? = nil) {
    self.memo = memo
    self.steps = steps
    self.partialReply = partialReply
  }

  private enum CodingKeys: String, CodingKey {
    case steps, partialReply
  }

  public init(from decoder: any Decoder) throws {
    memo = try Memo(from: decoder)
    let container = try decoder.container(keyedBy: CodingKeys.self)
    steps = try container.decode([StepEntry].self, forKey: .steps)
    partialReply = try container.decodeIfPresent(PartialReply.self, forKey: .partialReply)
  }

  public func encode(to encoder: any Encoder) throws {
    try memo.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(steps, forKey: .steps)
    try container.encodeIfPresent(partialReply, forKey: .partialReply)
  }
}

/// `GET /v1/memos`: one page, newest first. `nextCursor` is `nil` on the last page. Soft-deleted memos are not listed.
public struct MemoPage: Codable, Hashable, Sendable {
  public var items: [Memo]
  public var nextCursor: String?

  public init(items: [Memo], nextCursor: String? = nil) {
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

/// The answer to a `result` long-poll: HTTP 200 (`ready`) or 202 (`pending`, the wait elapsed first).
public enum MemoResult: Hashable, Sendable {
  case ready(Memo)
  case pending(Memo)

  public var memo: Memo {
    switch self {
    case .ready(let memo), .pending(let memo): memo
    }
  }
}
