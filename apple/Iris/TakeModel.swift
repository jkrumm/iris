import Foundation
import IrisCapture
import IrisCore
import Observation
import os

/// What the take screen, the banner and the record button show: the one take in progress and what can be done with it. The
/// take itself is the capture session's; this follows its updates.
///
/// A take bound to a thread (a voice reply from the thread screen) has its own hold-to-talk control and does not show up
/// here.
@MainActor
@Observable
final class TakeModel {
  /// How many bars of the level history the take screen draws.
  static let levelBars = 44

  private(set) var state = TakeState.idle
  private(set) var levels = [Float](repeating: 0.08, count: TakeModel.levelBars)
  /// The microphones the take can use, refreshed when the picker opens.
  private(set) var inputs: [InputPort] = []
  /// Memos still on their way up (typed, voiced or replies), not counting the take being recorded.
  private(set) var sending = 0
  /// Memos that wait for the user's retry.
  private(set) var stuck = 0
  /// What did not go through, in words for the user. Written through `report` only, so no message replaces another.
  var failure: String?
  /// The full take screen is up (otherwise a running take shows as the banner).
  var showsFull = false
  var showsInputPicker = false
  /// Told of the new conversation a take of this screen became: a Hermes take that continues no thread, ended and sent here. A
  /// stop from the Live Activity or an intent does not move the app.
  @ObservationIgnored var onConversation: (Memo) -> Void = { _ in }
  private(set) var isEnding = false
  /// How many takes have opened since launch, a thread's hold-to-talk included: a spoken reply that waited on a download
  /// sees that one opened and closed meanwhile.
  private(set) var takesStarted = 0
  private var pausedAt: Date?
  private var pausedTotal: TimeInterval = 0
  private var currentMemo: MemoID?

  private let controller: TakeController
  /// The presets of the connected server; `nil` leaves the take screen without a chip.
  @ObservationIgnored private let presets: PresetStore?
  private let now: () -> Date
  /// The text of the on-device live preview, shown on the take screen only.
  let preview: LivePreviewModel
  /// The pictures of the take: each is queued as soon as it is added, so it uploads while the take records.
  let tray = AttachmentTray()
  @ObservationIgnored private var pictureSink: TakePictureSink?
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "take")

  init(controller: TakeController, presets: PresetStore? = nil, now: @escaping () -> Date = { Date() }) {
    self.controller = controller
    self.presets = presets
    self.now = now
    preview = LivePreviewModel(source: controller.preview)
    let sink = TakePictureSink(controller: controller)
    pictureSink = sink
    tray.sink = sink
    sink.onRefused = { [weak self] in self?.pictureRefused() }
  }

  /// The alert says it wherever the tray's notice is not on screen: the take minimised, ending or over, or a Transcribe take,
  /// whose screen has no tray.
  private func pictureRefused() {
    guard !(isActive && !isEnding && showsFull && offersPictures) else { return }
    reportPictureRefused()
  }

  private func reportPictureRefused() {
    report(String(localized: "A picture could not be added to the recording.", comment: "Take failure"))
  }

  // MARK: What the views read

  /// A take of this screen is in progress (anything between the start and the end, a failed recorder included).
  var isActive: Bool { state.phase != .idle && state.request?.holdToTalk != true }

  var isPaused: Bool { state.phase == .paused }

  /// Any take holds the microphone (starting, recording, paused or stopping), a thread's hold-to-talk included, unlike
  /// ``isActive``. A spoken reply waits for it.
  var isCapturing: Bool { Self.isCapturing(state.phase) }

  private static func isCapturing(_ phase: TakePhase) -> Bool {
    switch phase {
    case .starting, .recording, .paused, .stopping: true
    case .idle, .failed: false
    }
  }

  /// Whether a new take can start (a server is saved, a recorder exists, none runs).
  var canStart: Bool { controller.canStart && state.phase == .idle }

  /// The instant the timer counts from: the take's start moved forward by what was paused.
  var timerStart: Date? { state.startedAt?.addingTimeInterval(pausedTotal) }

  /// Where the timer stands still while the take is paused or its recorder failed.
  /// A failed take's recorder has stopped too, so its timer stands still from that moment.
  var timerFrozenAt: Date? { state.phase == .paused || state.phase == .failed ? pausedAt : nil }

  /// The chat's name of a take that goes to one, once the factory said it.
  private var receiverName: (memo: MemoID, name: String)?
  /// A take that is a plain transcript because no chat could be named: its screen asks for one once it is sent.
  private var chatQuestion: MemoID?

  func showReceiver(_ name: String, for memo: MemoID) { receiverName = (memo, name) }

  func asksChat(for memo: MemoID) { chatQuestion = memo }

  /// What the take is, or who gets its words.
  var modeTitle: String {
    guard state.request?.to != nil else {
      return (state.request.flatMap { MemoMode(rawValue: $0.mode) } ?? .hermes).recordTitle
    }
    guard let receiverName, receiverName.memo == state.memoID else {
      return String(localized: "To a chat", comment: "Take screen: the words go to a chat, not named yet")
    }
    return String(localized: "To \(receiverName.name)", comment: "Who gets the words; the argument is a chat")
  }

  var inputName: String? { state.inputName }

  // MARK: Model preset

  var presetCatalog: PresetCatalog { presets?.catalog ?? PresetCatalog() }

  /// The chip is for a take Hermes answers: Transcribe runs no model, and a server without presets offers none. The pick lives in
  /// the take's request, so the next take starts at the default again and an offline take keeps its own.
  var offersPreset: Bool {
    guard !presetCatalog.isEmpty, let request = state.request else { return false }
    return MemoMode(rawValue: request.mode) != .transcribe
  }

  /// Pictures are for a take Hermes answers: the server refuses them on a Transcribe memo, so the take screen offers none there.
  var offersPictures: Bool {
    guard let request = state.request else { return false }
    return MemoMode(rawValue: request.mode) != .transcribe
  }

  /// The preset the take runs on if sent now: the pick, else the default.
  var shownPreset: ModelPreset? { presetCatalog.shown(chosen: state.request?.preset) }

  var presetOptions: [PresetOption] { presetCatalog.options(chosen: state.request?.preset) }

  var isPresetAboveDefault: Bool { shownPreset.map(presetCatalog.isAboveDefault) ?? false }

  /// Changes the preset until the take is sent.
  func choosePreset(_ id: String) async {
    guard isActive, !isEnding else { return }
    await controller.setPreset(id)
  }

  /// The banner's second line: what else is on its way.
  var sendingText: String? {
    var parts: [String] = []
    if sending > 0 {
      parts.append(String(localized: "\(sending) sending", comment: "Take banner: memos still being sent"))
    }
    if stuck > 0 {
      parts.append(String(localized: "\(stuck) stuck", comment: "Take banner: memos that could not be sent"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  var screenNotice: String? {
    guard state.phase == .failed else { return nil }
    guard let reason = state.failure else {
      return String(localized: "The recorder stopped.", comment: "Take screen notice")
    }
    return String(localized: "The recorder stopped: \(reason)", comment: "Take screen notice")
  }

  // MARK: Following the take

  /// Follows the session and the queue until the task is cancelled. Started once by the root view.
  func run() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await self.followState() }
      group.addTask { await self.followLevels() }
      group.addTask { await self.followQueue() }
    }
  }

  /// The stream `make` asks the controller for, waiting for the capture queue to open while it is closed (an unreadable
  /// outbox at launch, a reset, the first unlock): it opens later through any caller, and this wakes on that, no polling.
  /// `nil` only when the task is cancelled.
  private func streamOnceOpen<Stream>(_ make: (TakeController) async -> Stream?) async -> Stream? {
    while !Task.isCancelled {
      if let stream = await make(controller) { return stream }
      guard await controller.waitUntilOpen() else { return nil }
    }
    return nil
  }

  private func followState() async {
    guard let updates = await streamOnceOpen({ await $0.updates() }) else { return }
    for await take in updates {
      apply(take)
      await controller.sessionUpdated(take)
    }
  }

  private func followLevels() async {
    guard let stream = await streamOnceOpen({ await $0.levels() }) else { return }
    for await level in stream where state.phase == .recording {
      levels.removeFirst()
      levels.append(min(max(level, 0.08), 1))
    }
  }

  private func followQueue() async {
    await refreshQueue()
    for await _ in await controller.queueChanges() { await refreshQueue() }
  }

  private func refreshQueue() async {
    let items = await controller.queuedItems()
    stuck = items.count(where: \.isStuck)
    sending = items.count { item in
      switch item.state {
      case .waiting, .sending: item.kind != .removal
      case .recording, .failed: false
      }
    }
  }

  func apply(_ take: TakeState) {
    // The take screen closes with the take, and its notice with it: a stop from the Live Activity or an intent says it again.
    if take.phase == .idle, tray.notice == .notAdded { reportPictureRefused() }
    if take.memoID != currentMemo {
      currentMemo = take.memoID
      // The pictures of the take before belong to it (queued, or deleted with it).
      _ = tray.take()
      pictureSink?.reset()
      pausedAt = nil
      pausedTotal = 0
      levels = [Float](repeating: 0.08, count: Self.levelBars)
      // A take opens on the full screen; the banner is what it becomes when the user browses on.
      if take.phase != .idle, take.request?.holdToTalk != true { showsFull = true }
    }
    // The recorder is not running while paused or failed: the timer stands still from the first such snapshot.
    let stopped = take.phase == .paused || take.phase == .failed
    if stopped, pausedAt == nil {
      pausedAt = now()
    } else if !stopped, let pausedAt {
      pausedTotal += now().timeIntervalSince(pausedAt)
      self.pausedAt = nil
    }
    if !isCapturing, Self.isCapturing(take.phase) { takesStarted += 1 }
    state = take
    followPreview(of: take)
    if take.phase == .idle {
      _ = tray.take()
      showsFull = false
      showsInputPicker = false
    }
  }

  /// The preview lives from the start of a take of this screen to the moment it stops; a pause only stops the audio.
  private func followPreview(of take: TakeState) {
    switch take.phase {
    case .starting, .recording, .paused:
      if take.request?.holdToTalk != true, let memoID = take.memoID { preview.begin(memo: memoID) }
    case .stopping, .idle, .failed:
      preview.end()
    }
  }

  // MARK: Actions

  /// `threadID` binds the take to a thread: a Transcribe take continues that transcript (the first part's id).
  func start(mode: MemoMode = .hermes, threadID: String? = nil) async {
    guard canStart else { return }
    failure = nil
    do {
      try await controller.start(mode: mode, threadID: threadID)
    } catch {
      reportStartFailure(error)
    }
  }

  /// Puts a start that did not go through where the user sees it (the alert of `RootView`). The Record control starts the take
  /// through an intent, with the app on screen: a failure there must not stay in the intent's result.
  func reportStartFailure(_ error: any Error) {
    if let error = error as? StartMemoError {
      report(String(localized: error.localizedStringResource))
      return
    }
    logger.error("take not started: \(String(describing: error), privacy: .public)")
    report(String(localized: "Iris could not start recording.", comment: "Take failure"))
  }

  /// Says that a take that was sent holds only what the recorder had before it gave up (the alert of `RootView`). The
  /// island's Stop and the intents hand theirs here too: the alert shows when the app is opened.
  func reportCutShort(_ result: TakeResult?) {
    guard result?.failure != nil else { return }
    report(RecordingWords.cutShortSent)
  }

  /// A take can end with more than one thing to say, and the alert is one: a second message joins the first.
  private func report(_ message: String) {
    guard let failure else {
      failure = message
      return
    }
    if !failure.contains(message) { self.failure = "\(failure)\n\(message)" }  // l10n:ignore two localized messages
  }

  /// Ends the take and sends it.
  func stop() async {
    guard isActive, !isEnding else { return }
    isEnding = true
    defer { isEnding = false }
    // Read before the stop: the session is idle after it.
    let opens = opensConversation || (chatQuestion != nil && chatQuestion == state.memoID)
    chatQuestion = nil
    do {
      guard let take = try await controller.stop() else {
        report(String(localized: "Nothing was recorded.", comment: "Take failure"))
        return
      }
      reportCutShort(take)
      if opens {
        onConversation(
          await controller.createdMemo(take.memoID) ?? .outgoingTake(take.memoID, startedAt: take.startedAt))
      }
    } catch CaptureError.recordingFailed(let reason) {
      logger.error("take lost, the recorder failed: \(reason, privacy: .public)")
      report(String(localized: "The recording failed, so nothing was kept.", comment: "Take failure"))
    } catch {
      logger.error("take not stopped: \(String(describing: error), privacy: .public)")
      report(String(localized: "Iris could not stop the recording.", comment: "Take failure"))
    }
  }

  private var opensConversation: Bool {
    guard let request = state.request else { return false }
    return MemoMode(rawValue: request.mode) != .transcribe && request.threadID == nil && request.holdToTalk != true
  }

  /// Drops the take; nothing is sent, and the server is told to delete a memo it already created.
  func discard() async {
    guard isActive, !isEnding else { return }
    isEnding = true
    defer { isEnding = false }
    do {
      try await controller.cancel()
    } catch {
      logger.error("take not discarded: \(String(describing: error), privacy: .public)")
      report(String(localized: "Iris could not discard the recording.", comment: "Take failure"))
    }
  }

  func togglePause() async {
    guard state.phase == .recording || state.phase == .paused else { return }
    await controller.togglePause()
  }

  func openInputPicker() async {
    inputs = await controller.route().availableInputs
    showsInputPicker = true
  }

  func pickInput(_ port: InputPort) async {
    showsInputPicker = false
    do {
      try await controller.switchInput(to: port.uid)
    } catch {
      logger.error("input not switched: \(String(describing: error), privacy: .public)")
      report(String(localized: "Could not switch the microphone.", comment: "Take failure"))
    }
  }
}

/// Said alike by the take screen's alert and a conversation's toast.
enum RecordingWords {
  static var cutShortSent: String {
    String(
      localized: "The recording stopped early. What was recorded was sent.",
      comment: "Shown when the recorder gave up mid-take and the part it had went out")
  }
}
