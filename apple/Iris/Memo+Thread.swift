import Foundation
import IrisCore
import IrisUI

extension Memo {
  /// A memo that continues another memo's session (`threadId != id`): the History row's thread marker. `act` gives every Hermes
  /// memo its own session id as `threadId`, so a memo in its own session, or without a thread, is not marked.
  nonisolated var continuesThread: Bool {
    guard let threadId, !isDeleted else { return false }
    return threadId != id
  }

  /// The row's conversation holds posts after the read mark (every device shares the mark).
  nonisolated var hasUnreadPosts: Bool { (conversation?.unread ?? 0) > 0 }

  /// What a list row is keyed and opened by: the conversation's first memo for a row of the collapsed list (it stays the same when a
  /// reply makes another memo the row's newest), else the memo itself. Opening it shows the whole conversation.
  nonisolated var rowID: String { conversation?.id ?? id }

  /// The headline of a list row: a conversation's title (the first turn's headline), else the memo's own.
  var listHeadline: String { conversation?.title ?? rowHeadline }

  /// The row stands for a conversation, or is a memo that continues one: the thread marker.
  nonisolated var isConversationRow: Bool { conversation != nil || continuesThread }

  /// The memo's rendered Mermaid blocks keyed by fence index, as the PNGs of both appearances.
  nonisolated var mermaidAssets: [Int: MermaidAsset] {
    var assets: [Int: MermaidAsset] = [:]
    for block in replyBlocks where block.kind == .mermaid {
      assets[block.index] = MermaidAsset(
        light: ReplyAssetRef(memoID: id, assetID: block.png.light),
        dark: ReplyAssetRef(memoID: id, assetID: block.png.dark), width: block.width, height: block.height)
    }
    return assets
  }

  /// The memo's reply artifacts (charts, tables, documents) keyed by kind and per-kind fence index.
  nonisolated var artifactAssets: [ArtifactAsset.Key: ArtifactAsset] {
    var assets: [ArtifactAsset.Key: ArtifactAsset] = [:]
    for artifact in replyArtifacts {
      let kind: ArtifactBlock.Kind = artifact.kind == .show ? .show : .doc
      let format: ArtifactAsset.Format? =
        switch artifact.format {
        case .markdown: .markdown
        case .html: .html
        case nil: nil
        }
      let asset = ArtifactAsset(
        ref: ReplyAssetRef(memoID: id, assetID: artifact.assetId), kind: kind, index: artifact.index,
        title: artifact.title, format: format, bytes: artifact.bytes)
      assets[asset.key] = asset
    }
    return assets
  }

  /// What the pending answer says while the pipeline is before `act`.
  var pendingCaption: String {
    switch state {
    case .receiving: String(localized: "Receiving the recording…", comment: "Pending answer in a thread")
    case .received: String(localized: "Transcribing…", comment: "Pending answer in a thread")
    case .transcribed, .routed: String(localized: "Asking Hermes…", comment: "Pending answer in a thread")
    default: String(localized: "Working…", comment: "Pending answer in a thread")
    }
  }
}

extension Memo {
  /// The quiet line above the memo's reply: its steps, or for a reply from before steps the tools it used; `nil` when it took none.
  /// A step the server never saw end (the server stopped mid-step) reads as done: nothing is running in a finished reply.
  var activityRecap: ActivityRecap? {
    let steps = activity.map { ActivityStep($0, label: ToolActivityText.label(for:)) }.map { step in
      var step = step
      if step.state == .running { step.state = .done }
      return step
    }
    let recap = ActivityRecap(steps: steps, toolNames: steps.isEmpty ? actions : [])
    return recap.isEmpty ? nil : recap
  }
}

extension ConversationTurn {
  /// The turn of a conversation entry: the answer carries its memo's Mermaid renders and artifacts, a pending one the pipeline's progress.
  init(_ entry: ConversationEntry) {
    let content: Content =
      switch entry.kind {
      case .user(let text): .user(text, gist: entry.memo.transcriptGist)
      case .reply(let markdown):
        .assistant(
          markdown, mermaid: entry.memo.mermaidAssets, artifacts: entry.memo.artifactAssets,
          recap: entry.memo.activityRecap)
      case .pending: .pending(entry.memo.stepProgress, caption: entry.memo.pendingCaption)
      case .failed(let error):
        .failed(error ?? String(localized: "This turn failed.", comment: "Failed turn in a thread"))
      }
    var pictures: MemoPictures?
    if case .user = entry.kind { pictures = MemoPictures(entry.memo) }
    // An agent's post is the answer bubble of its sender; `from` is set on posts only.
    var sender: String?
    var chat: MemoChat?
    var isStopped = false
    if case .reply = entry.kind {
      sender = entry.memo.from
      chat = entry.memo.chat
      isStopped = entry.memo.stopped
    }
    self.init(
      id: entry.id, memoID: entry.memo.id, date: entry.date, content: content, pictures: pictures, sender: sender,
      chat: chat, isStopped: isStopped)
  }
}
