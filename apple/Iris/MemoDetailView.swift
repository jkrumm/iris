import IrisCore
import IrisUI
import SwiftUI

/// The detail of a memo that is a document (Transcribe mode, or a deleted memo), top to bottom: the whole title, one quiet line
/// (kind, day, time, length), the recording player, then what was said as a document in reading size (a pending line while the
/// transcript is on its way). Copy transcript is the toolbar's top right button. At the bottom: the
/// icon-only retry, "Send to a chat" (primary, when the factory is there and the words are not sent) and Continue recording (glass). Details (step waterfall, cost, copy rows, ids) open as a sheet from the toolbar; a failed
/// memo shows its error in the header. A Hermes memo opens the conversation screen instead. It reloads when `refreshToken`
/// changes (History bumps it on a `memo.updated` event).
struct MemoDetailView: View {
  @State private var model: MemoDetailModel
  @State private var playback: MemoPlayback
  @State private var isRecordingExpanded = false
  @State private var showsDetails = false
  @Environment(TakeModel.self) private var take: TakeModel?
  @Environment(FactorySends.self) private var factory: FactorySends?
  @State private var choosesChat = false
  @State private var transcriptUnread = false
  private let refreshToken: () -> Int

  init(model: MemoDetailModel, refreshToken: @escaping () -> Int = { 0 }) {
    _model = State(initialValue: model)
    _playback = State(
      initialValue: MemoPlayback(
        memoID: model.memo.id, recordingDuration: model.memo.audioSeconds ?? 0, speech: model.speech))
    self.refreshToken = refreshToken
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.Spacing.sectionTop) {
        header
        if let factory { FactorySendRow(sends: factory, memo: model.memo) }
        document
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.top, Theme.Spacing.xs)
      .padding(.bottom, Theme.Spacing.xl)
    }
    .accessibilityIdentifier("memo.detail")
    .takeBanner()
    .background(Theme.Surface.background)
    .scrollEdgeEffectStyle(.soft, for: .bottom)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: Theme.Spacing.sm) {
        MemoDetailFailureToast(model: model)
        MemoDetailActions(model: model)
        if offersSend {
          sendButton
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
        if let target = model.continuationTarget {
          continueRecordingButton(thread: target)
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
      }
      .irisFloatingBarBackdrop(edge: .bottom)
    }
    .navigationTitle(String(localized: "Memo", comment: "Navigation title of the memo detail"))
    .reportsScreen("memo.detail")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.hidden, for: .tabBar)
    .toolbar {
      if model.wholeTranscript != nil {
        ToolbarItem(placement: .topBarTrailing) { copyTranscriptButton }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(
          String(localized: "Details", comment: "Toolbar button that opens a memo's details"),
          systemImage: "info.circle"
        ) {
          showsDetails = true
        }
        .accessibilityIdentifier("memo.details.open")
      }
    }
    .sheet(isPresented: $showsDetails) {
      MemoDetailsSheet(
        memos: [model.memo], selectedID: model.memo.id, showsPlayers: false, makeDetail: { _ in model },
        memoRevision: { _ in refreshToken() })
    }
    .factoryChatPicker(isPresented: $choosesChat, sends: factory) { target in
      // A continued transcript whose other parts did not load would go out as a part of itself.
      guard model.memo.mode != .transcribe || model.memo.threadId == nil || model.thread != nil else {
        transcriptUnread = true
        return
      }
      guard let text = model.wholeTranscript else { return }
      factory?.send(memoID: model.memo.id, target: target, text: text)
    }
    .onChange(of: asksForChat, initial: true) {
      guard asksForChat else { return }
      factory?.pickerMemoID = nil
      choosesChat = true
    }
    .factoryTranscriptUnread($transcriptUnread)
    .task(id: refreshToken()) { await model.load() }
    .task(id: model.audioRequest) { await playback.recording.load(model.audioRequest) }
    .onAppear { playback.attach() }
    .onDisappear { playback.teardown() }
  }

  // MARK: Sections

  private var header: some View {
    let memo = model.memo
    return VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      // A memo with no title of its own has its text clipped as the headline: the document below says it, so the title is left out.
      if !Memo.title(memo.rowHeadline, repeats: memo.plainTranscript ?? "") {
        Text(verbatim: memo.rowHeadline)
          .themeFont(.title3, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("memo.headline")
      }
      Text(verbatim: model.readingLine)
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .accessibilityIdentifier("memo.reading.line")
      if memo.state == .failed, let error = memo.error {
        Text(verbatim: error)
          .themeFont(.callout)
          .foregroundStyle(Theme.Status.bad)
      }
    }
  }

  /// A transcript that is read, a factory to send it to and no send yet.
  private var offersSend: Bool {
    model.wholeTranscript != nil && model.memo.to == nil && factory?.base != nil
      && factory?.send(of: model.memo.id) == nil
  }

  /// The memo this screen should ask a chat for, once there is a transcript to send.
  private var asksForChat: Bool { factory?.pickerMemoID == model.memo.id && offersSend }

  private var sendButton: some View {
    Button {
      choosesChat = true
    } label: {
      Label(FactoryWords.send, systemImage: "paperplane")
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(.irisPrimary)
    .controlSize(.large)
    .accessibilityIdentifier("detail.factory")
  }

  /// Records another part of this transcript: a Transcribe take bound to its first part. The new text lands below the earlier
  /// parts once it is transcribed; offline the take waits in the outbox like any other.
  private func continueRecordingButton(thread: String) -> some View {
    Button {
      Task { await take?.start(mode: .transcribe, threadID: thread) }
    } label: {
      Label(
        String(localized: "Continue recording", comment: "Detail: records another part of this transcript"),
        systemImage: MemoMode.transcribe.recordIcon
      )
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.glass)
    .controlSize(.large)
    .disabled(take?.canStart != true)
    .accessibilityHint(
      String(localized: "Records more and adds the text below this transcript.", comment: "Detail: hint")
    )
    .accessibilityIdentifier("detail.continue")
  }

  /// The reason most people open a transcript: one icon at the top right that copies it, confirms in place and taps the haptic.
  private var copyTranscriptButton: some View {
    let isCopied = model.copied == .transcript
    return Button {
      model.copy(.transcript)
    } label: {
      Label(
        isCopied
          ? String(localized: "Copied", comment: "Detail: confirmation after Copy")
          : String(localized: "Copy transcript", comment: "Detail: copies the transcript as plain text"),
        systemImage: isCopied ? "checkmark" : "doc.on.doc"
      )
      .contentTransition(.symbolEffect(.replace))
    }
    .animation(.snappy(duration: 0.25), value: isCopied)
    .sensoryFeedback(.success, trigger: model.copyCount)
    .accessibilityIdentifier("detail.copy")
  }

  // MARK: Document

  /// What was said, one part after another, oldest first (the open recording's player above its own text), or the pending line
  /// while the pipeline works. A failed memo has the error in the header, a failed later part under its text.
  @ViewBuilder private var document: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sectionTop) {
      ForEach(model.parts) { part in
        partView(part)
      }
    }
  }

  @ViewBuilder private func partView(_ part: Memo) -> some View {
    let isOpen = part.id == model.memo.id
    VStack(alignment: .leading, spacing: Theme.Spacing.sectionTop) {
      if isOpen, model.audioRequest != nil { player }
      if let text = part.plainTranscript {
        VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
          // The parts of a continued transcript tell when each was said; a single one has the time in the line above.
          if model.parts.count > 1 {
            Text(verbatim: part.timeText)
              .themeFont(.footnote)
              .foregroundStyle(Theme.Ink.muted)
          }
          if let pictures = MemoPictures(part) { MemoPicturesView(pictures) }
          Text(verbatim: text)
            .themeFont(.body)
            .lineSpacing(Theme.Spacing.snug)
            .foregroundStyle(Theme.Ink.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(isOpen ? "detail.transcript" : "detail.transcript.part")
        }
        .contextMenu {
          Button(String(localized: "Copy", comment: "Copies one part of a transcript")) { model.copyPart(part) }
        }
      }
      if part.state == .failed, !isOpen, let error = part.error {
        Text(verbatim: error)
          .themeFont(.callout)
          .foregroundStyle(Theme.Status.bad)
      } else if part.state != .failed, !part.state.isResultReady {
        PendingTurnView(progress: part.stepProgress, caption: part.pendingCaption)
      }
    }
  }

  private var player: some View {
    MemoRecordingPlayer(playback: playback, isExpanded: $isRecordingExpanded)
  }
}
