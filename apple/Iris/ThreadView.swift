import CoreGraphics
import IrisCore
import IrisUI
import SwiftUI

/// One conversation as a rendered document: a turn per question and answer, an answer still on its way as a pending
/// turn with the pipeline's dashes, and a bar at the bottom to reply by text or hold to talk. The toolbar's Details button opens
/// the details sheet on the newest answer (earlier ones one step away), a bubble's context menu on its own memo, and a failed
/// turn has its Retry under it. It reloads when `refreshToken` changes (History bumps a memo's revision on its
/// `memo.updated` event), and the reply replaces the pending turn with a short fade.
struct ThreadView: View {
  @State private var model: ThreadModel
  @State private var isOnScreen = false
  @State private var zoomed: ZoomedImage?
  @State private var details: DetailsTarget?
  /// VoiceOver goes back to the toolbar's Details button when the sheet closes.
  @AccessibilityFocusState private var detailsFocused: Bool

  private func returnToDetailsButton() { detailsFocused = true }
  /// The shared speech player and media routes, through the detail model the app builds for the anchor: what the answers' play
  /// controls speak with.
  @State private var voice: MemoDetailModel?
  /// A reply was started from this screen's controls: leaving stops it, as it does on the Details screen.
  @State private var startedReply = false
  private let refreshToken: (ThreadModel) -> Int
  private let counts: () -> [String: Int]
  private let makeDetail: (Memo) -> MemoDetailModel
  private let memoRevision: (String) -> Int
  private let liveEvents: () -> AsyncStream<ServerEvent>
  private let onRead: (_ threadID: String, _ unread: Int) -> Void
  /// How long a conversation with unread posts is on screen before it counts as read.
  private let readDelay: Duration
  @Environment(\.scenePhase) private var scenePhase
  @Environment(ConversationRouter.self) private var router: ConversationRouter?
  @Environment(ConversationPresence.self) private var presence: ConversationPresence?
  @Environment(CallModel.self) private var call: CallModel?
  @Environment(TakeModel.self) private var take: TakeModel?
  @Environment(FactorySends.self) private var factory: FactorySends?
  @State private var choosesChat = false
  /// Counts the keyboard requests of a link or notification (the reply bar focuses its field on each).
  @State private var keyboardRequest = 0
  /// The source the plus button of the reply bar chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?

  private struct ZoomedImage: Identifiable {
    let id = UUID()
    let image: CGImage
  }

  private struct ReadKey: Equatable {
    let unread: Int
    let chats: [Int: Int]
  }

  private struct PresenceKey: Equatable {
    let threadID: String?
    let memoIDs: [String]
  }

  /// The memo the Details sheet opens on; the sheet steps through all the conversation's memos.
  private struct DetailsTarget: Identifiable {
    let memoID: String
    var id: String { memoID }
  }

  /// - Parameters:
  ///   - refreshToken: Folds what History knows of this conversation (its memos' revisions, its memo count) into one number the screen reloads on.
  ///   - counts: History's event counts per memo, read as a load begins.
  ///   - makeDetail: Builds the model of a memo's Details sheet, and the Retry of a failed turn.
  ///   - memoRevision: History's revision of one memo, which the Details sheet reloads on.
  ///   - liveEvents: A stream of the live events (`ready`, `memo.delta`, `memo.activity`) while the screen is up; the default ends at once.
  ///   - onSent: Told of every memo this screen creates (History lists it at once).
  ///   - onRead: Told the unread count the server answered with when the read mark was set, after `readDelay` on screen.
  init(
    model: ThreadModel, refreshToken: @escaping (ThreadModel) -> Int = { _ in 0 },
    counts: @escaping () -> [String: Int] = { [:] },
    makeDetail: @escaping (Memo) -> MemoDetailModel, memoRevision: @escaping (String) -> Int = { _ in 0 },
    onSent: @escaping (Memo) -> Void = { _ in },
    liveEvents: @escaping () -> AsyncStream<ServerEvent> = { AsyncStream { $0.finish() } },
    onRead: @escaping (_ threadID: String, _ unread: Int) -> Void = { _, _ in }, readDelay: Duration = .seconds(1)
  ) {
    self.onRead = onRead
    self.readDelay = readDelay
    model.onSent = onSent
    model.onRead = onRead
    _model = State(initialValue: model)
    self.refreshToken = refreshToken
    self.counts = counts
    self.makeDetail = makeDetail
    self.memoRevision = memoRevision
    self.liveEvents = liveEvents
  }

  var body: some View {
    ConversationScroll(
      turns: model.turns, unread: model.unread, isLoaded: model.isLoaded, onInteraction: { presence?.touch() },
      content: { window in
        VStack(alignment: .leading, spacing: Theme.Spacing.turnGap) {
          header
          if let showEarlier = window.showEarlier { EarlierMessagesButton(action: showEarlier) }
          ConversationTurnList(
            turns: window.turns, style: .phone, dayTitle: { HistoryDaySection.title(of: $0) },
            plainText: { PlainMarkdown.text(from: $0) }, onCopy: { model.copy($0) }, canShare: true,
            onOpenImage: { zoomed = ZoomedImage(image: $0) },
            onDetails: { details = DetailsTarget(memoID: $0) },
            onRetry: { id in
              guard let memo = model.memo(id: id) else { return }
              Task { await model.retry(makeDetail(memo)) }
            },
            onStop: { id in Task { await model.stop(memoID: id) } }, stopping: model.stopping,
            reply: replyControls, asks: askControls,
            onResend: { id in Task { await model.resend(memoID: id) } })
          if let notice = model.loadNotice {
            ThreadLoadNotice(
              text: notice,
              retryTitle: model.detail == nil
                ? String(localized: "Try again", comment: "Retries loading a thread")
                : String(localized: "Retry", comment: "Loads a conversation again, under its offline line")
            ) {
              Task { await model.load(counts: counts()) }
            }
          }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, Theme.Spacing.inset)
        .padding(.bottom, Theme.Spacing.lg)
        .basaltAnimation(.smooth(duration: 0.4), value: model.turns.map(\.id))
      }
    )
    .accessibilityIdentifier("thread.view")
    // One artifact page starts once the conversation is drawn, so its first card renders warm.
    .task {
      guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
      ArtifactPagePool.shared.warm()
    }
    // A tap anywhere (the reply bar included) makes a restored conversation the owner's (`TakeThreadBinding`).
    .simultaneousGesture(TapGesture().onEnded { presence?.touch() })
    .sensoryFeedback(.success, trigger: model.copyCount)
    .takeBanner()
    .background(Theme.Surface.background)
    .scrollEdgeEffectStyle(.soft, for: .bottom)
    .overlay { placeholder }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: Theme.Spacing.barGap) {
        failureToast
        heldCard
        replyBar
      }
      .floatingBarBackdrop(edge: .bottom)
    }
    // Solid behind the status bar and the inline navigation bar: scrolled text never ghosts through the glass.
    .statusBarScrim()
    .navigationTitle(model.title)
    .reportsScreen("thread")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      // A phone glyph calls Hermes in this conversation; a transcript is no conversation with Hermes.
      if let call, call.isOffered, let threadID = model.threadID, model.detail?.thread.kind != "transcript" {
        ToolbarItem(placement: .topBarTrailing) {
          Button(
            String(localized: "Call Hermes", comment: "Toolbar button that starts a call in this conversation"),
            systemImage: "phone"
          ) {
            Task { await call.start(conversationID: threadID) }
          }
          .accessibilityIdentifier("thread.call")
        }
      }
      // The newest finished turn's words, as the Details button takes the newest turn.
      if factory?.base != nil, let spoken = model.memos.last(where: { $0.plainTranscript != nil }),
        spoken.to == nil, factory?.send(of: spoken.id) == nil
      {
        ToolbarItem(placement: .topBarTrailing) {
          Button(FactoryWords.send, systemImage: "paperplane") { choosesChat = true }
            .accessibilityIdentifier("thread.factory")
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(
          String(localized: "Details", comment: "Toolbar button that opens a memo's details"),
          systemImage: "info.circle"
        ) {
          if let newest = model.memos.last { details = DetailsTarget(memoID: newest.id) }
        }
        .accessibilityIdentifier("thread.details")
        .accessibilityFocused($detailsFocused)
      }
    }
    .factoryChatPicker(isPresented: $choosesChat, sends: factory) { target in
      guard let spoken = model.memos.last(where: { $0.plainTranscript != nil }) else { return }
      guard let text = spoken.plainTranscript else { return }
      factory?.send(memoID: spoken.id, target: target, text: text)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let factory, let sent = model.memos.last(where: { factory.send(of: $0.id) != nil }) {
        FactorySendRow(sends: factory, memo: sent)
          .padding(.horizontal, Theme.Spacing.screenMargin)
      }
    }
    .task(id: refreshToken(model)) { await model.load(counts: counts()) }
    .task { await model.followOutbox() }
    .task {
      for await event in liveEvents() { await model.apply(event) }
    }
    // Posts count as read, here and in their chats, once the conversation has been on screen for a moment; leaving first cancels the
    // wait. Posts that arrive meanwhile restart it (the id is what there is to mark).
    .task(id: ReadKey(unread: model.unread, chats: model.chatReadMarks)) {
      guard model.unread > 0 || !model.chatReadMarks.isEmpty else { return }
      await model.read(after: readDelay)
    }
    .onAppear {
      isOnScreen = true
      model.reclaimHeld()
      if voice == nil { voice = makeDetail(model.anchor) }
    }
    // A link or notification opened this conversation with an input forward. `.voice` is Part B's: the router's pending request
    // carries it and the take starts there; here it opens like `.none`.
    .onChange(of: router?.focusRevision, initial: true) {
      guard router?.takeFocus(forAnyOf: Set(model.memoIDs)) == .keyboard else { return }
      keyboardRequest += 1
    }
    .onChange(of: PresenceKey(threadID: model.threadID, memoIDs: model.memoIDs), initial: true) {
      presence?.show(anchorID: model.anchor.id, threadID: model.threadID, memoIDs: model.memoIDs)
    }
    // The owner's other device offers this conversation while it is on screen; leaving ends the offer.
    .userActivity(ConversationActivity.type, isActive: isOnScreen && model.handoff != nil) { activity in
      model.handoff?.write(to: activity)
    }
    .onDisappear {
      isOnScreen = false
      stopReplyStartedHere()
      presence?.hide(anchorID: model.anchor.id)
      // A picture viewer or the camera over the conversation is not leaving it.
      if !ScreenCover.isPresented { sendVoiceOnLeaving() }
      model.handOver()
    }
    // A link or a notification takes the screen while a cover hides this one, so no `onDisappear` follows.
    .onChange(of: router?.pending?.id) { if ScreenCover.isPresented { sendVoiceOnLeaving() } }
    .onChange(of: router?.pendingAsk?.id) { if ScreenCover.isPresented { sendVoiceOnLeaving() } }
    // Locked or in the background nobody sees the card: the reply goes at once.
    .onChange(of: scenePhase) {
      guard scenePhase != .active else { return }
      Task { await model.replyBar.sendHeld() }
    }
    // The recorder gave up for good: what it recorded is sent now, not when the user next looks at the timer.
    .onChange(of: voiceTakeFailed, initial: true) {
      guard voiceTakeFailed, model.replyBar.voiceStartedAt != nil else { return }
      Task { await model.endVoice(cancelled: false, sendsAtOnce: scenePhase != .active) }
    }
    .sheet(item: $details, onDismiss: returnToDetailsButton) { target in
      MemoDetailsSheet(
        memos: model.memos, selectedID: target.memoID, makeDetail: makeDetail, memoRevision: memoRevision)
    }
    .fullScreenCover(item: $zoomed) { item in
      ZoomableImageView(
        image: item.image, title: String(localized: "Diagram", comment: "Title of the full diagram view"),
        onClose: { zoomed = nil })
    }
  }

  /// The inline player of each finished answer that can speak: the summary or the full reply, through the app's one player.
  private var replyControls: ReplyControls? {
    guard let voice else { return nil }
    let speech = voice.speech
    return ReplyControls(
      playback: { id in
        guard speech.memoID == id else { return .idle }
        let player = speech.player
        return ReplyPlayback(
          isActive: player.isLoaded || player.isLoading, isPlaying: player.isPlaying, isLoading: player.isLoading,
          position: player.position, duration: player.duration, choice: speech.variant.map(ReplyPlayChoice.init))
      },
      canPlay: { id in model.memo(id: id).map { voice.media.speech(for: $0) != nil } ?? false },
      onToggle: { id in
        guard let memo = model.memo(id: id) else { return }
        startedReply = true
        // What the player holds for this memo pauses or resumes in its own form; nothing held starts the summary.
        let variant: SpeechVariant? = speech.memoID == id ? speech.variant : SpeechVariant.summary
        Task { await speech.toggle(memo, source: voice.media, variant: variant) }
      },
      onPlay: { id, choice in
        guard let memo = model.memo(id: id) else { return }
        startedReply = true
        Task { await speech.toggle(memo, source: voice.media, variant: SpeechVariant(choice)) }
      },
      onSeek: { id, seconds in
        guard speech.memoID == id else { return }
        speech.player.seek(to: seconds)
      })
  }

  /// The cards of the replies' questions; "Own answer" goes to the reply bar.
  private var askControls: AskControls {
    AskControls(
      slot: { id in model.memo(id: id).flatMap { model.asks.slot(for: $0) } },
      onOwnAnswer: { keyboardRequest += 1 })
  }

  // MARK: Sections

  /// One quiet line under the bar's title: the rounds and the day.
  @ViewBuilder private var header: some View {
    if let line = metaLine {
      Text(verbatim: line)
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
    }
  }

  private var metaLine: String? {
    let parts = [
      model.turnCount > 0 ? ThreadCopy.turnCount(model.turnCount) : nil,
      model.turns.first?.date.map { HistoryDaySection.title(of: $0) },
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Only when there is nothing to show: the anchor's own turns stand in for a thread that has not loaded.
  @ViewBuilder private var placeholder: some View {
    if model.detail == nil && model.turns.isEmpty && !model.loadFailed { ProgressView() }
  }

  private var replyBar: some View {
    @Bindable var bar = model.replyBar
    return ThreadReplyBar(
      text: $bar.draft, holdStartedAt: bar.voiceStartedAt, countStartedAt: bar.recordingStartedAt,
      isVoiceAvailable: model.canRecordVoice, isTextEnabled: model.canType,
      onSend: { Task { await model.sendDraft() } },
      onHoldBegan: { model.beginVoice() },
      onHoldEnded: { cancelled in
        Task { await model.endVoice(cancelled: cancelled, sendsAtOnce: scenePhase != .active) }
      },
      focusRequest: keyboardRequest, presetChip: model.receiverChat == nil ? presetChip : nil,
      showsPresetAlways: model.showsPresetAlways,
      tray: model.canAttach && model.receiverChat == nil ? bar.tray : nil, onAttach: { attachmentRequest = $0 },
      receiver: receiver
    )
    .attachmentSources(tray: bar.tray, request: $attachmentRequest)
  }

  private var receiver: ThreadReplyBar.Receiver? {
    guard model.offersReceiver else { return nil }
    return ThreadReplyBar.Receiver(
      chat: model.receiverChat?.title, onSwitch: model.canSwitchReceiver ? { model.switchReceiver() } : nil)
  }

  @ViewBuilder private var heldCard: some View {
    if let held = model.replyBar.held {
      HeldReplyCard(
        reply: held, onDrop: { Task { await model.replyBar.dropHeld() } },
        onEdit: { Task { await model.replyBar.editHeld() } },
        onSend: { Task { await model.replyBar.sendHeld() } })
    }
  }

  /// The model of the next reply; nothing for a server without presets.
  private var presetChip: PresetChip? {
    guard let current = model.shownPreset else { return nil }
    return PresetChip(
      current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault,
      identifier: "thread.reply.preset", onSelect: { model.choosePreset($0) })
  }

  @ViewBuilder private var failureToast: some View {
    if let failure = model.failure {
      ToastBanner(message: failure.message)
        .padding(.horizontal, Theme.Spacing.barInset)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityIdentifier("thread.toast")
    }
  }

  /// Leaving the conversation ends a reply its own controls started (any answer of the thread), never one the app started by
  /// itself (the auto-read).
  private func stopReplyStartedHere() {
    guard startedReply, let speech = voice?.speech else { return }
    startedReply = false
    if let id = speech.memoID, model.memoIDs.contains(id) { speech.stop(memoID: id) }
  }

  private var voiceTakeFailed: Bool {
    take?.state.phase == .failed && take?.state.request?.holdToTalk == true
  }

  /// Only the cross and the upward slide throw a voice reply away: leaving the conversation sends it, and the screen the user
  /// lands on says how it went.
  private func sendVoiceOnLeaving() {
    // A reply waiting on its card, or released and still ending, goes out as the user leaves, as one still recording does.
    guard model.replyBar.voiceStartedAt != nil else {
      Task { await model.replyBar.sendHeld() }
      return
    }
    model.dismissFailure()
    let router = router
    Task {
      await model.endVoice(cancelled: false, sendsAtOnce: true)
      router?.announce(
        model.failure?.message
          ?? String(
            localized: "Voice reply sent", comment: "Toast after leaving a conversation sent the running voice reply"))
    }
  }
}
