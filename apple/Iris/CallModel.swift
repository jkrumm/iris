import Foundation
import IrisCore
import IrisTelemetry
import IrisUI
import Observation

/// The one voice call of the app: starts it (the system call, the offer, the server's answer), follows it (levels, who speaks,
/// what Hermes does, the last sentence) and ends it on every path. The call screen, its bar, the conversation's phone glyph, the
/// round button of the record row and the Hermes-anrufen intent all go through it.
///
/// A take and a call never run together: a call refuses to start while a take holds the microphone, and the take controller
/// refuses while a call runs (`StartMemoError/callRunning`). The call holds the take controller's capture claim, so a spoken reply
/// waits for it as it does for a take.
@MainActor
@Observable
final class CallModel: CallSystemHandler {
  enum Phase: Equatable {
    case idle
    /// The system call, the offer and the answer are on their way.
    case connecting
    case live
    case ending
  }

  /// How the call ended, which decides what is said and whether the conversation opens.
  private enum Ending {
    case user
    case system
    case server(CallEndReason?)
    case failure(String)
  }

  /// Opens a conversation; `isCurrent` is false once a newer call owns the screen, and the app then pushes nothing.
  typealias OpenConversation = (_ id: String, _ isCurrent: @escaping @MainActor () -> Bool) async -> Void

  static let levelBars = 44
  /// Louder than this on a side counts as that side speaking.
  static let speechThreshold: Float = 0.12
  /// A line of what Hermes does stays this long without a newer one.
  static let activityLifetime: TimeInterval = 8

  private(set) var phase = Phase.idle
  /// The server takes calls: the call buttons are drawn and the intent starts one. The last answer, until a newer one.
  private(set) var isOffered = false
  /// The full call screen is up (otherwise a running call shows as the bar).
  var showsFull = false
  private(set) var isMuted = false
  private(set) var isSpeaker = false
  /// A telephone call holds the line.
  private(set) var isHeld = false
  private(set) var levels = [Float](repeating: 0.08, count: CallModel.levelBars)
  private(set) var speaking = CallParty.nobody
  private(set) var activity: String?
  private(set) var sentence: CallSentence?
  private(set) var startedAt: Date?
  /// A refusal, a failure or a cap in words; the root shows it and clears it.
  var failure: String?

  @ObservationIgnored private let api: any CallAPI
  @ObservationIgnored private let system: any CallSystem
  @ObservationIgnored private let makeMedia: @MainActor () -> any CallMedia
  @ObservationIgnored private let isConfigured: () -> Bool
  @ObservationIgnored private let serverKey: () -> String?
  @ObservationIgnored private let isUnreadable: () -> Bool
  @ObservationIgnored private let offers: any CallOfferStore
  @ObservationIgnored private let requestPermission: @Sendable () async -> Bool
  @ObservationIgnored private let isRecording: () -> Bool
  @ObservationIgnored private let claimAudio: () -> Int
  @ObservationIgnored private let releaseAudio: (Int) async -> Void
  @ObservationIgnored private let openConversation: OpenConversation
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let language: () -> String
  @ObservationIgnored private let log: (String, [String: AttributeValue]) -> Void
  @ObservationIgnored private let pollInterval: Duration
  @ObservationIgnored private let connectTimeout: Duration
  /// How long the conversation waits for the server's record of the end before it opens anyway.
  @ObservationIgnored private let endTimeout: Duration

  @ObservationIgnored private var media: (any CallMedia)?
  /// The last call's media: the system deactivates the audio session after the call has ended, and that still has to reach it.
  @ObservationIgnored private var closedMedia: (any CallMedia)?
  /// The media of a hang-up, muted and still open until the server has the end: closed sooner, the provider's close of the
  /// session reaches the server first and the call is recorded as the provider's.
  @ObservationIgnored private var leavingMedia: (any CallMedia)?
  @ObservationIgnored private var call: VoiceCall?
  /// The server the call started on. A connection saved during it gets none of its requests and opens none of its words.
  @ObservationIgnored private var origin: Origin?
  @ObservationIgnored private var limits: CallLimits?
  @ObservationIgnored private var callUUID: UUID?
  @ObservationIgnored private var systemStarted = false
  @ObservationIgnored private var audioClaim: Int?
  @ObservationIgnored private var activityAt: Date?
  @ObservationIgnored private var tones = CallToneSchedule()
  @ObservationIgnored private var epoch = 0
  @ObservationIgnored private var refreshing = false
  @ObservationIgnored private var refreshAgain = false
  @ObservationIgnored private var mediaTask: Task<Void, Never>?
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var timeoutTask: Task<Void, Never>?

  init(
    api: any CallAPI, system: any CallSystem, makeMedia: @escaping @MainActor () -> any CallMedia,
    isConfigured: @escaping () -> Bool, isUnreadable: @escaping () -> Bool = { false },
    requestPermission: @escaping @Sendable () async -> Bool,
    isRecording: @escaping () -> Bool, claimAudio: @escaping () -> Int = { 0 },
    releaseAudio: @escaping (Int) async -> Void = { _ in },
    openConversation: @escaping OpenConversation = { _, _ in },
    now: @escaping () -> Date = { Date() },
    language: @escaping () -> String = { Locale.preferredLanguages.first ?? "de" },
    log: @escaping (String, [String: AttributeValue]) -> Void = { DeviceLog.shared.event($0, $1) },
    pollInterval: Duration = .milliseconds(120), connectTimeout: Duration = .seconds(20),
    endTimeout: Duration = .seconds(3), serverKey: @escaping () -> String? = { nil },
    offers: any CallOfferStore = InMemoryCallOfferStore()
  ) {
    self.api = api
    self.system = system
    self.makeMedia = makeMedia
    self.isConfigured = isConfigured
    self.isUnreadable = isUnreadable
    self.requestPermission = requestPermission
    self.isRecording = isRecording
    self.claimAudio = claimAudio
    self.releaseAudio = releaseAudio
    self.openConversation = openConversation
    self.now = now
    self.language = language
    self.log = log
    self.pollInterval = pollInterval
    self.connectTimeout = connectTimeout
    self.endTimeout = endTimeout
    self.serverKey = serverKey
    self.offers = offers
    isOffered = serverKey().map { offers.isOffered(server: $0) } ?? false
    system.handler = self
  }

  // MARK: What the views read

  /// A call is on, whatever its phase.
  var isActive: Bool { phase != .idle }

  /// The state the call screen and the bar draw.
  var screenState: CallScreenState {
    CallScreenState(
      phase: screenPhase, start: startedAt, frozenAt: isHeld ? now() : nil, speaking: speaking, levels: levels,
      activity: activity, sentence: sentence, notice: nil, isMuted: isMuted, isSpeaker: isSpeaker)
  }

  private var screenPhase: CallScreenState.Phase {
    switch phase {
    case .idle, .connecting: .connecting
    case .live: isHeld ? .held : .live
    case .ending: .ending
    }
  }

  // MARK: Actions

  /// Asks the server whether it takes calls (at launch and on every return to the foreground). A 404 is a server without the
  /// route, so no calls; any other failure keeps the last answer.
  func refreshOffer() async {
    guard let server = serverKey() else {
      isOffered = false
      return
    }
    isOffered = offers.isOffered(server: server)
    let answer: Bool
    do {
      answer = try await api.capabilities().calls
    } catch APIError.unexpectedStatus(404), APIError.server(404, _) {
      answer = false
    } catch {
      return
    }
    // The connection changed while the question was out: the answer belongs to the old server.
    guard server == serverKey() else { return }
    offers.save(answer, server: server)
    isOffered = answer
  }

  /// Starts a call that continues `conversationID`, or a new conversation. Refused with a line when a take runs, nothing is
  /// connected or the microphone is refused. A start while a call runs only opens its screen.
  func start(conversationID: String? = nil) async {
    // swiftlint:disable:previous cyclomatic_complexity function_body_length - one decision in order, a split for the number alone hides it
    guard phase == .idle else {
      showsFull = true
      return
    }
    guard isConfigured() else {
      failure = isUnreadable() ? CallWords.keychainUnreadable : CallWords.notConfigured
      return
    }
    guard !isRecording() else {
      failure = CallWords.recordingRuns
      log("call.refused", ["reason": "take_running"])
      return
    }
    reset()
    // The audio session is one: the last call's media closes before this call's takes it.
    closeLeaving()
    // An earlier call's words are not this call's: the intent reads `failure` to say whether this one started.
    failure = nil
    phase = .connecting
    showsFull = true
    epoch += 1
    let epoch = epoch
    audioClaim = claimAudio()
    log("call.start", ["continues": .bool(conversationID != nil)])
    guard await requestPermission() else {
      finish(.failure(CallWords.microphone))
      return
    }
    guard epoch == self.epoch else { return }
    let media = makeMedia()
    self.media = media
    follow(media)
    let id = UUID()
    callUUID = id
    do {
      try media.configureAudioSession()
    } catch {
      finish(.failure(CallWords.audio))
      return
    }
    do {
      try await system.start(id: id, name: CallWords.name)
    } catch {
      guard epoch == self.epoch else { return }
      finish(.failure(CallWords.systemRefused))
      return
    }
    // An End that came while the system call was opening has already finished the model; the system's call is ended here, or it
    // would stay on the Lock Screen with nothing behind it.
    guard epoch == self.epoch else {
      system.reportEnded(id: id, failed: false)
      return
    }
    systemStarted = true
    let server = api.pinned()
    origin = (server, serverKey())
    do {
      let offer = try await media.makeOffer()
      // A mute set before the offer had no track to reach.
      applyMute()
      let response = try await server.startCall(
        StartCallRequest(offer: offer, conversationId: conversationID, language: language()))
      guard epoch == self.epoch else {
        _ = try? await server.endCall(id: response.call.id)
        return
      }
      call = response.call
      limits = response.limits
      guard let answer = response.answer else { throw CallMediaError.answer("the server sent no answer") }
      try await media.apply(answer: answer)
    } catch {
      guard epoch == self.epoch else { return }
      finish(.failure(CallWords.start(error)))
      return
    }
    timeoutTask = Task { [weak self, connectTimeout] in
      try? await Task.sleep(for: connectTimeout)
      guard let self, !Task.isCancelled, epoch == self.epoch, phase == .connecting else { return }
      finish(.failure(CallWords.noConnection))
    }
  }

  /// Hangs up: through the system, which tells `systemEnded()`; the call ends here directly when the system cannot.
  func end() async {
    guard phase == .connecting || phase == .live else { return }
    phase = .ending
    media?.stopTone()
    guard let id = callUUID, systemStarted else {
      finish(.user)
      return
    }
    do {
      try await system.requestEnd(id: id)
    } catch {
      finish(.user)
    }
  }

  func toggleMute() async {
    guard let id = callUUID, phase == .connecting || phase == .live else { return }
    let target = !isMuted
    do {
      try await system.requestMute(id: id, muted: target)
    } catch {
      systemMuted(target)
    }
  }

  func toggleSpeaker() {
    guard phase == .connecting || phase == .live else { return }
    isSpeaker.toggle()
    media?.setSpeaker(isSpeaker)
  }

  /// Follows the server's events: a progress line, a new sentence, the end the server decided.
  func observe<Events: AsyncSequence>(_ events: Events) async where Events.Element == ServerEvent {
    do {
      for try await event in events {
        if case .callUpdated(let update) = event { handle(update) }
      }
    } catch {
      // The stream ended with an error: History reconnects and opens a new one, which the root hands to this model again.
    }
  }

  func handle(_ update: CallEvent) {
    guard update.id == call?.id, phase != .idle else { return }
    if let line = update.activity {
      activity = line
      activityAt = now()
    }
    if update.state == .ended {
      finish(.server(update.reason))
    } else {
      if tones.setTasks(update.tasks ?? 0) { media?.stopTone() }
      Task { await refreshDetail() }
    }
  }

  // MARK: The system's side

  func systemAudioChanged(isActive: Bool) {
    if isActive {
      media?.setAudioEnabled(true)
    } else {
      (media ?? closedMedia)?.setAudioEnabled(false)
    }
  }

  func systemEnded() {
    finish(.system)
  }

  func systemMuted(_ muted: Bool) {
    isMuted = muted
    applyMute()
  }

  func systemHeld(_ held: Bool) {
    isHeld = held
    if held { media?.stopTone() }
    applyMute()
    log("call.held", ["held": .bool(held)])
  }

  func systemReset() {
    finish(.failure(CallWords.lost))
  }

  // MARK: The call's life

  private func follow(_ media: any CallMedia) {
    mediaTask = Task { [weak self] in
      for await event in media.events {
        guard let self else { return }
        switch event {
        case .connected: goLive()
        case .lost(let reason):
          log("call.media_lost", ["reason": .string(reason)])
          finish(.failure(CallWords.lost))
        }
      }
    }
  }

  private func goLive() {
    guard phase == .connecting else { return }
    timeoutTask?.cancel()
    phase = .live
    startedAt = now()
    tones.heard(at: now())
    if let callUUID { system.reportConnected(id: callUUID) }
    log("call.live", [:])
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, let media = self.media else { return }
        let sample = await media.sampleLevels()
        record(sample)
        try? await Task.sleep(for: pollInterval)
      }
    }
    Task { await refreshDetail() }
  }

  private func record(_ sample: CallLevels) {
    let loudest = max(sample.you, sample.hermes)
    levels.removeFirst()
    levels.append(min(max(loudest, 0.08), 1))
    if loudest < Self.speechThreshold {
      speaking = .nobody
    } else {
      speaking = sample.you >= sample.hermes ? .you : .hermes
    }
    sound()
    if let at = activityAt, now().timeIntervalSince(at) > Self.activityLifetime {
      activity = nil
      activityAt = nil
    }
  }

  /// The tones of a working call: none over speech, on a held line or after a hang-up.
  private func sound() {
    guard phase == .live, !isHeld else { return }
    guard speaking == .nobody else {
      tones.heard(at: now())
      media?.stopTone()
      return
    }
    guard let tone = tones.due(at: now()), let media else { return }
    log("call.tone", ["kind": .string(tone.rawValue), "played": .bool(media.play(tone))])
  }

  private func applyMute() {
    media?.setMuted(isMuted || isHeld)
  }

  /// The last sentence, from the server's record; calls that overlap share one read.
  private func refreshDetail() async {
    guard let id = call?.id, let server = origin?.api else { return }
    if refreshing {
      refreshAgain = true
      return
    }
    refreshing = true
    defer { refreshing = false }
    repeat {
      refreshAgain = false
      if let detail = try? await server.call(id: id), let last = detail.messages.last, call?.id == id {
        sentence = CallSentence(speaker: last.role == .owner ? .you : .hermes, text: last.content)
      }
    } while refreshAgain
  }

  /// Ends the call on every path, once, and at once: the microphone, the system's call, the screen, the capture claim and the
  /// words. Nothing here suspends, so no other end and no new call can come in between. The server's end and the conversation
  /// follow in `settle`. The media closes here, except on the owner's hang-up of a server call (`leavingMedia`).
  private func finish(_ ending: Ending) {
    guard phase != .idle else { return }
    epoch += 1
    pollTask?.cancel()
    timeoutTask?.cancel()
    mediaTask?.cancel()
    media?.stopTone()
    let isHangUp =
      switch ending {
      case .user, .system: call != nil
      case .server, .failure: false
      }
    if isHangUp {
      media?.setMuted(true)
      leavingMedia = media
    } else {
      media?.close()
    }
    closedMedia = media
    if let callUUID, systemStarted {
      switch ending {
      case .system: break
      case .failure: system.reportEnded(id: callUUID, failed: true)
      case .user, .server: system.reportEnded(id: callUUID, failed: false)
      }
    }
    let started = call
    let origin = origin ?? (api, serverKey())
    let claim = audioClaim
    switch ending {
    case .failure(let message): failure = message
    case .server(let reason): failure = CallWords.cap(reason, limits: limits)
    case .user, .system: break
    }
    reset()
    phase = .idle
    showsFull = false
    let ended = epoch
    // A task of its own: `finish` runs inside the tasks it has just cancelled, which would cancel what follows.
    Task { await settle(started, of: origin, ending: ending, claim: claim, endedAt: ended) }
  }

  /// What follows an end: the claim is released, the server is told and the conversation opens, unless a newer call owns the
  /// screen by then.
  /// The client of the server a call is on, and that server's key.
  private typealias Origin = (api: any CallAPI, key: String?)

  private func settle(_ started: VoiceCall?, of origin: Origin, ending: Ending, claim: Int?, endedAt ended: Int) async {
    if let claim { await releaseAudio(claim) }
    var record = started
    switch ending {
    case .server(let reason):
      record?.state = .ended
      record?.reason = reason
    case .user, .system, .failure:
      if let started {
        let leaving = leavingMedia
        record = await endOnServer(started, on: origin.api)
        // A newer call has closed it already, and closing it again would switch that call's audio off.
        if leaving === leavingMedia { closeLeaving() }
      }
    }
    log(
      "call.end",
      ["reason": .string(record?.reason?.rawValue ?? Self.name(of: ending)), "seconds": .int(record?.seconds ?? 0)])
    switch ending {
    case .failure: break
    case .user, .system, .server:
      // Another server has no conversation of this call.
      if let record, serverKey() == origin.key {
        await openConversation(record.conversationId) { [weak self] in self?.epoch == ended }
      }
    }
  }

  private func closeLeaving() {
    leavingMedia?.close()
    leavingMedia = nil
  }

  /// Tells the server the call is over and waits at most `endTimeout` for its record, for the conversation's sake (its entry
  /// gets its length and its speech). The request is never cancelled by the wait: it goes on until it answers or the network
  /// gives it up, and a call whose end is lost is closed by the server's idle cap.
  private func endOnServer(_ call: VoiceCall, on server: any CallAPI) async -> VoiceCall {
    let (answers, answer) = AsyncStream<VoiceCall?>.makeStream()
    Task { answer.yield(try? await server.endCall(id: call.id)) }
    let timer = Task { [endTimeout] in
      try? await Task.sleep(for: endTimeout)
      answer.yield(nil)
    }
    defer { timer.cancel() }
    var iterator = answers.makeAsyncIterator()
    return await iterator.next().flatMap { $0 } ?? call
  }

  private static func name(of ending: Ending) -> String {
    switch ending {
    case .user: "user"
    case .system: "system"
    case .server: "server"
    case .failure: "failure"
    }
  }

  private func reset() {
    media = nil
    call = nil
    origin = nil
    limits = nil
    callUUID = nil
    systemStarted = false
    audioClaim = nil
    isMuted = false
    isSpeaker = false
    isHeld = false
    levels = [Float](repeating: 0.08, count: Self.levelBars)
    speaking = .nobody
    activity = nil
    activityAt = nil
    tones = CallToneSchedule()
    sentence = nil
    startedAt = nil
  }
}

/// What a call says in words.
enum CallWords {
  static var name: String { String(localized: "Hermes", comment: "The name of the call in the system's call screen") }

  static var notConfigured: String {
    String(localized: "Connect Iris to your server in Settings first.", comment: "Call refused: no server saved")
  }

  static var keychainUnreadable: String {
    String(localized: "The Keychain cannot be read.", comment: "Connection: the saved token could not be read")
  }

  static var notAvailable: String {
    String(localized: "Calls are not available yet.", comment: "Call refused: the server takes no calls")
  }

  static var recordingRuns: String {
    String(
      localized: "A recording is running. Stop it before you call Hermes.",
      comment: "Call refused: a take holds the microphone")
  }

  static var microphone: String {
    #if os(macOS)
      String(
        localized:
          "Iris needs the microphone to call Hermes. Allow it in System Settings › Privacy & Security › Microphone.",
        comment: "Call failure on the Mac: microphone access refused")
    #else
      String(
        localized: "Iris needs the microphone to call Hermes. Allow it in Settings.",
        comment: "Call failure: microphone access refused")
    #endif
  }

  static var audio: String {
    String(localized: "Iris could not prepare the audio for the call.", comment: "Call failure: the audio session")
  }

  static var systemRefused: String {
    String(
      localized: "The phone did not start the call. Another call may be running.",
      comment: "Call failure: CallKit refused the outgoing call")
  }

  static var noConnection: String {
    String(
      localized: "The call did not connect. Try again.", comment: "Call failure: the media did not connect in time")
  }

  static var lost: String {
    String(localized: "The connection was lost, so the call ended.", comment: "Call failure: the media path is gone")
  }

  /// A start that failed, by what the server or the network said.
  static func start(_ error: any Error) -> String {
    switch error {
    case APIError.transport:
      return String(
        localized: "No network. Check your connection and try again.", comment: "Call failure: no network")
    case APIError.unauthorized:
      return notConfigured
    case APIError.server(let status, _):
      switch status {
      case 409:
        return String(
          localized: "A call is already running on your server.",
          comment: "Call failure: the server's one call is taken")
      case 404:
        return String(localized: "That conversation is gone.", comment: "Call failure: the conversation was deleted")
      default:
        return String(
          localized: "Calls are not available on your server right now.", comment: "Call failure: the server refused")
      }
    default:
      return String(localized: "The call could not be started.", comment: "Call failure: anything else")
    }
  }

  /// What the server's end says, when it was not the owner's hang-up: a cap with its time, or a cut line.
  static func cap(_ reason: CallEndReason?, limits: CallLimits?) -> String? {
    switch reason {
    case .client, nil:
      return nil
    case .maxDuration:
      let minutes = (limits?.maxSeconds ?? 1800) / 60
      return String(
        localized: "The call ended at the limit of \(minutes) minutes.",
        comment: "Call ended at the server's longest duration")
    case .idle:
      let minutes = max(1, (limits?.idleSeconds ?? 180) / 60)
      return String(
        localized: "The call ended after \(minutes) minutes of silence.",
        comment: "Call ended after the server's idle time")
    case .provider, .sidebandLost, .shutdown, .error:
      return String(localized: "The call was cut off.", comment: "Call ended by the server or the voice provider")
    }
  }
}
