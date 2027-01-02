import IrisCore
import IrisUI
import SwiftUI

extension View {
  /// The ink of a toolbar control: the system's label color, the one the plain buttons draw in. The window's tint is the accent
  /// (selection, focus rings) and a Menu would take it, so every toolbar control sets this, and the toolbar reads as one grey row.
  func macToolbarInk() -> some View { tint(.primary) }
}

/// The detail toolbar's controls of one memo, in two groups: `primary` (read, copy, retry, play the recording, details) and
/// `flags` (favorite, archive, delete). The pane puts each in a toolbar group; the snapshot run draws the same two in a strip of
/// ours, because the window's own toolbar comes out blank on a host with no display.
struct MacDetailToolbar {
  let root: MacCompositionRoot
  let model: MacMemoDetailModel
  let player: MacAudioPlayer
  let memo: Memo
  /// The memo's row in the window's list when the list holds one: a conversation's row is its newest memo, so the flags and Delete
  /// read and act on it (its state, the thread's favorite), while the controls above stay on the memo that is open.
  var row: Memo?

  private var flagged: Memo { row ?? memo }

  @ViewBuilder var primary: some View {
    // Sending a transcript on is its next step, so it leads there; a conversation keeps it further along.
    if !memo.isConversation { factoryControl }
    callControl
    MacSpeakerMenu(root: root, player: player, memo: memo)
    continueButton
    copyControl
    if memo.isConversation { factoryControl }
    retryControl
    MacRecordingButton(root: root, player: player, memo: memo)
    detailsButton
  }

  @ViewBuilder var flags: some View {
    let actions = MacMemoActions(root: root, model: root.windowHistory)
    Button(
      flagged.favorite
        ? String(localized: "Unfavorite", comment: "Context menu")
        : String(localized: "Favorite", comment: "Context menu"),
      systemImage: flagged.favorite ? "star.fill" : "star"
    ) { actions.toggleFavorite(flagged) }
    .macToolbarInk()
    .macTooltip((flagged.favorite ? MacMemoControl.unfavorite : .favorite).tip())
    Button(
      flagged.archived
        ? String(localized: "Unarchive", comment: "Context menu")
        : String(localized: "Archive", comment: "Context menu"),
      systemImage: flagged.archived ? "tray.and.arrow.up" : "archivebox"
    ) { actions.toggleArchived(flagged) }
    .macToolbarInk()
    .macTooltip((flagged.archived ? MacMemoControl.unarchive : .archive).tip())
    if flagged.state.isDeletable {
      Button(String(localized: "Delete", comment: "Context menu"), systemImage: "trash") {
        actions.requestDelete(flagged)
      }
      .macToolbarInk()
      .disabled(root.deletingIDs.contains(flagged.id))
      .macTooltip(
        MacMemoControl.delete.tip(
          disabledBecause: root.deletingIDs.contains(flagged.id) ? MacMemoControl.deleteRunning : nil)
      )
    }
  }

  @ViewBuilder private var factoryControl: some View {
    if root.factory.base != nil, memo.plainTranscript != nil, memo.to == nil, root.factory.send(of: memo.id) == nil {
      Button(FactoryWords.send, systemImage: "paperplane") { root.factoryRequest = memo }
        .macToolbarInk()
        .macTooltip(
          MacTooltip(
            FactoryWords.send,
            String(localized: "Its words go to a chat of the software factory.", comment: "Tooltip of the action"))
        )
        .accessibilityIdentifier("mac.detail.factory")
    }
  }

  private var detailsButton: some View {
    Button(
      String(localized: "Details", comment: "Detail toolbar: opens the memo's details"), systemImage: "info.circle"
    ) { model.isShowingDetails.toggle() }
    .macToolbarInk()
    .macTooltip(MacMemoControl.details.tip())
    .popover(isPresented: Bindable(model).isShowingDetails, arrowEdge: .bottom) {
      MacMemoDetailsPopover(root: root, model: model)
    }
    .accessibilityIdentifier("mac.detail.details")
  }

  /// Records another part of this transcript: a Transcribe take bound to its first part, stopped by the toolbar's Stop like any take.
  /// A Hermes conversation is called about from here; drawn only while the server takes calls.
  @ViewBuilder private var callControl: some View {
    if root.call.isOffered, model.isChat, let thread = model.replyThreadID {
      Button(
        String(localized: "Call Hermes", comment: "Detail toolbar: a call that continues this conversation"),
        systemImage: "phone"
      ) { root.startCall(conversationID: thread) }
      .macToolbarInk()
      .disabled(root.call.isActive)
      .macTooltip(MacMemoControl.call.tip(disabledBecause: root.call.isActive ? MacMemoControl.callRunning : nil))
      .accessibilityIdentifier("mac.detail.call")
    }
  }

  @ViewBuilder private var continueButton: some View {
    if let target = model.continuationTarget, !root.recording.isRecording {
      Button(
        String(localized: "Continue recording", comment: "Detail toolbar: records another part of this transcript"),
        systemImage: "text.alignleft"
      ) { root.recording.toggle(mode: .transcribe, threadID: target) }
      .macToolbarInk()
      .macTooltip(MacMemoControl.continueRecording.tip())
      .accessibilityIdentifier("mac.detail.continue")
    }
  }

  /// One thing to copy is a button that copies at once; a menu only when there are two (the transcript and the reply).
  @ViewBuilder private var copyControl: some View {
    let targets = model.copyTargets
    if targets.count == 1, let target = targets.first {
      Button {
        model.copy(target)
      } label: {
        copyLabel
      }
      .macToolbarInk()
      .macTooltip((target == .transcript ? MacMemoControl.copyTranscriptNow : .copyReplyNow).tip())
      .accessibilityIdentifier("mac.detail.copy")
    } else if targets.count > 1 {
      Menu {
        Button(String(localized: "Copy transcript", comment: "Detail toolbar menu")) { model.copy(.transcript) }
          .help(MacMemoControl.copyTranscript.help)
        Button(String(localized: "Copy reply", comment: "Detail toolbar menu")) { model.copy(.reply) }
          .help(MacMemoControl.copyReply.help)
      } label: {
        copyLabel
      }
      .menuIndicator(.hidden)
      .macToolbarInk()
      .macTooltip(MacMemoControl.copyMenu.tip())
      .accessibilityIdentifier("mac.detail.copy")
    }
  }

  private var copyLabel: some View {
    Label(
      model.copied == nil
        ? String(localized: "Copy", comment: "Detail: copies the section as plain text")
        : String(localized: "Copied", comment: "Detail: confirmation after Copy"),
      systemImage: model.copied == nil ? "doc.on.doc" : "checkmark")
  }

  @ViewBuilder private var retryControl: some View {
    let steps = model.retrySteps
    if steps.count == 1, let step = steps.first {
      Button(
        String(localized: "Retry", comment: "Detail toolbar: retries a failed step"), systemImage: "arrow.clockwise"
      ) { Task { await model.retry(from: step) } }
      .macToolbarInk()
      .disabled(model.isRetrying)
      .macTooltip(
        MacMemoControl.retryTip(
          from: step.title, disabledBecause: model.isRetrying ? MacMemoControl.retryRunning : nil)
      )
      .accessibilityIdentifier("mac.detail.retry")
    } else if steps.count > 1 {
      Menu {
        MacRetryStepButtons(steps: steps) { step in Task { await model.retry(from: step) } }
      } label: {
        Label(
          String(localized: "Retry", comment: "Detail toolbar: retries a failed step"), systemImage: "arrow.clockwise")
      }
      .menuIndicator(.hidden)
      .macToolbarInk()
      .disabled(model.isRetrying)
      .macTooltip(MacMemoControl.retryMenu.tip(disabledBecause: model.isRetrying ? MacMemoControl.retryRunning : nil))
      .accessibilityIdentifier("mac.detail.retry")
    }
  }
}

/// The entries of a retry submenu, the same in the detail toolbar and the menu bar.
struct MacRetryStepButtons: View {
  let steps: [MemoStep]
  let retry: (MemoStep) -> Void

  var body: some View {
    ForEach(steps, id: \.self) { step in
      Button(String(localized: "Retry from \(step.title)", comment: "Button on the step a memo failed at")) {
        retry(step)
      }
      .help(MacMemoControl.retry(from: step.title))
    }
  }
}
