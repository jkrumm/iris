import IrisCore
import IrisUI
import SwiftUI

/// The main window's detail column. A Hermes memo is a chat (`Memo.isConversation`): the headline and one quiet metadata line, the
/// conversation as bubbles and the composer pinned at the foot to reply. A
/// transcribe-mode memo keeps the document layout: reply, summary and transcript as plain sections
/// with small uppercase labels, and no composer. Actions sit in the window toolbar, Details (steps, copy rows, ids, per answer) in a
/// popover from its Details button. It reloads when `refreshToken` changes (the
/// window's list bumps a memo's revision on its `memo.updated` event, for any memo of the open conversation), so a running turn
/// becomes its answer in place.
struct MacMemoDetailPane: View {
  let root: MacCompositionRoot
  let player: MacAudioPlayer
  @State private var model: MacMemoDetailModel
  @State private var zoomed: MacZoomedDiagram?
  @State private var artifactBudget = ArtifactIslandBudget()
  @Environment(\.openWindow) private var openWindow
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let bottom = "mac.detail.bottom"

  init(root: MacCompositionRoot, model: MacMemoDetailModel, player: MacAudioPlayer) {
    self.root = root
    self.player = player
    _model = State(initialValue: model)
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        content
          .environment(\.artifactIslandBudget, artifactBudget)
          .environment(\.openArtifact, OpenArtifactAction { openWindow(id: MacWindowID.artifact, value: $0) })
          .frame(maxWidth: Theme.Spacing.macReadableWidth, alignment: .leading)
          .padding(Theme.Spacing.macDetailMargin)
          .frame(maxWidth: .infinity)
      }
      // A conversation opens at its newest turn; a document at its top.
      .defaultScrollAnchor(model.isChat ? UnitPoint.bottom : UnitPoint.top, for: .initialOffset)
      .onChange(of: model.turns.last?.id) {
        withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
      }
    }
    .background(Theme.Surface.background)
    .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    .modifier(PictureDrop(tray: model.isChat ? model.replyThreadID.map { root.composer(for: $0).tray } : nil))
    .toolbar { toolbar }
    .task(id: refreshToken) { await model.load(counts: root.windowHistory.revisions) }
    // The running turn streams in: the window's list multicasts the stream's tool and text events.
    .task {
      for await event in root.windowHistory.liveEvents() { await model.apply(event) }
    }
    // Posts count as read, here and in their chats, once the conversation has been on screen for a second in the front window; losing
    // the window or leaving first cancels the wait, and posts that arrive meanwhile restart it.
    .task(id: readKey) {
      guard let key = readKey, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
      if key.unread > 0, let id = model.thread?.thread.id, await root.markRead(thread: id) { model.didRead() }
      await root.factory.markRead(key.chats)
    }
    // A memo opened from the popover or a banner may be past the window's filter or pages: the list takes it in, so its actions find it.
    .task(id: model.memo?.id) {
      guard let memo = model.memo else { return }
      await root.ensureHeld(memo)
    }
    // A transcript, a memo that ended with no thread and one that could not be read have no field: the list takes the keyboard
    // asked for it.
    .task(id: FieldlessKey(revision: root.focus.revision, hasNoField: hasNoField)) {
      if hasNoField, root.focus.take(.composer, memoID: model.memoID) { root.focus.ask(.list) }
    }
    .onChange(of: model.isShowingDetails) { if !model.isShowingDetails { root.focus.returnToList() } }
    .sheet(item: $zoomed) { item in
      MacDiagramSheet(image: item.image, onClose: { zoomed = nil })
    }
    .accessibilityIdentifier("mac.detail")
  }

  /// The changes of the conversation the window's list knows of and the stream's returns: either moving reloads the pane.
  private var refreshToken: Int {
    // A transcript's first part has no thread until something continues it: its own id names the thread then.
    root.windowHistory.conversationRevision(
      thread: model.memo?.threadId ?? model.memo?.transcriptThreadID, anchor: model.memoID, memos: model.revisions)
      &+ root.reconnects
  }

  /// The unread posts of the open conversation while the window is the front one; 0 (nothing to wait for) otherwise.
  private var readKey: ReadKey? {
    let key = ReadKey(unread: model.unread, chats: model.chatReadMarks)
    return root.isMainWindowFront && (key.unread > 0 || !key.chats.isEmpty) ? key : nil
  }

  /// No reply field will come. A running memo may still get its thread, and with it the field.
  private var hasNoField: Bool {
    guard let memo = model.memo else { return model.loadFailed }
    guard model.isChat, !memo.isDeleted else { return true }
    return model.replyThreadID == nil && (memo.state.isResultReady || memo.state == .failed)
  }

  private struct FieldlessKey: Equatable {
    let revision: Int
    let hasNoField: Bool
  }

  private struct ReadKey: Equatable {
    let unread: Int
    let chats: [Int: Int]
  }

  @ViewBuilder private var content: some View {
    if let memo = model.memo {
      VStack(alignment: .leading, spacing: Theme.Spacing.macSectionGap) {
        MacMemoHeader(memo: memo, totals: totals, showsError: !model.isChat)
        FactorySendRow(sends: root.factory, memoID: memo.id)
        if let failure = player.failure, player.failedMemoID == memo.id {
          Label(failure, systemImage: "speaker.slash")
            .macFont(.body)
            .foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("mac.detail.player-failure")
        }
        if model.isChat {
          chat(memo)
        } else {
          MacMemoSections(model: model)
        }
        if let failure = model.failure {
          Text(verbatim: failure).macFont(.body).foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("mac.detail.failure")
        }
        Color.clear.frame(height: 1).id(Self.bottom)
      }
    } else if model.loadFailed {
      ContentUnavailableView(
        String(localized: "Could not load the memo", comment: "Detail error title"),
        systemImage: "exclamationmark.triangle")
    } else {
      ProgressView().frame(maxWidth: .infinity).padding(Theme.Spacing.xl)
    }
  }

  /// The conversation as bubbles.
  @ViewBuilder private func chat(_ memo: Memo) -> some View {
    MacConversationView(
      turns: model.turns, onCopy: { model.copyTurn($0) }, onOpenImage: { zoomed = MacZoomedDiagram(image: $0) },
      reply: MacReplyControls.make(player: player, source: { root.mediaSource }, memo: { model.memo(id: $0) }),
      asks: AskControls(
        slot: { id in model.memo(id: id).flatMap { model.asks.slot(for: $0) } },
        onOwnAnswer: { root.focusComposer() }),
      onStop: { id in Task { await model.stop(memoID: id) } }, stopping: model.stopping
    )
    .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: model.turns)
    // Only a conversation of several memos is worth a warning; a memo alone in its session has its own turns to show.
    if model.threadFailed && model.continuesThread {
      Label(
        String(localized: "Could not load the conversation", comment: "Detail: a thread could not be read"),
        systemImage: "exclamationmark.triangle"
      )
      .macFont(.body)
      .foregroundStyle(Theme.Status.warn)
      .accessibilityIdentifier("mac.detail.conversation-error")
    }
  }

  /// The composer of the memo's conversation, pinned to the foot of the pane.
  @ViewBuilder private var composer: some View {
    if model.isChat, let threadId = model.replyThreadID {
      MacComposerBar(root: root, model: root.composer(for: threadId), conversation: model)
    }
  }

  private var totals: WaterfallBuilder.Totals? {
    model.detail.flatMap { WaterfallBuilder.totals(for: $0, now: .now) }
  }

  // MARK: Toolbar

  /// The memo as the list has it (a flag toggled a moment ago shows at once), else the detail's.
  private var liveMemo: Memo? {
    root.windowHistory.memos.first { $0.id == model.memoID } ?? model.memo
  }

  /// The list's row of the open memo: for a conversation its newest memo (the state and the thread's favorite), which the flags act on.
  private var listRow: Memo? {
    model.memo.flatMap { root.windowHistory.row(for: $0) }
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    if let memo = liveMemo {
      let bar = MacDetailToolbar(root: root, model: model, player: player, memo: memo, row: listRow)
      ToolbarItemGroup(placement: .primaryAction) { bar.primary }
      ToolbarItemGroup(placement: .primaryAction) { bar.flags }
    }
  }
}

/// The headline (18 pt semibold, selectable) and one quiet line under it: what it is, when, how long, what it cost.
private struct MacMemoHeader: View {
  let memo: Memo
  let totals: WaterfallBuilder.Totals?
  /// A chat shows a failure as its failed turn, so the header does not repeat it.
  let showsError: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.macHeaderGap) {
      Text(verbatim: memo.rowHeadline)
        .macFont(.title, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: Theme.Spacing.snug) {
        KindChip(label: memo.kindLabel, systemImage: memo.kindIcon)
          .accessibilityIdentifier("mac.detail.kind")
        Text(verbatim: metadata).lineLimit(1)
      }
      .macFont(.caption)
      .foregroundStyle(Theme.Ink.muted)
      if showsError, memo.state == .failed, let error = memo.error {
        Text(verbatim: error).macFont(.body).foregroundStyle(Theme.Status.bad)
          .textSelection(.enabled)
      }
    }
  }

  private var metadata: String {
    [
      memo.createdAt.formatted(date: .abbreviated, time: .shortened),
      memo.audioSeconds.map(DurationText.string(seconds:)),
      totals?.costUsd.map { StepText.dollars($0) },
    ]
    .compactMap { $0 }.joined(separator: " · ")
  }
}

/// A picture dropped anywhere on a conversation goes with the reply being written; a document takes none.
private struct PictureDrop: ViewModifier {
  let tray: AttachmentTray?

  func body(content: Content) -> some View {
    if let tray {
      content.attachmentDrop(tray: tray)
    } else {
      content
    }
  }
}
