import CoreGraphics
import IrisCore
import SwiftUI

/// Iris's answer as a turn of the conversation: a bubble on the panel surface on the left holding the reply as a rendered
/// document, the time under it. A `footer` (the detail's Play reply) sits inside the bubble under the reply; `onCopy` adds Copy, `shareText` Share… and `onDetails` Details
/// to its long press.
public struct AssistantTurnView<Footer: View>: View {
  private let markdown: String
  private let time: String
  private let mermaid: [Int: MermaidAsset]
  private let artifacts: [ArtifactAsset.Key: ArtifactAsset]
  private let identifier: String
  private let textRole: Theme.TextRole
  private let onOpenImage: (CGImage) -> Void
  private let onCopy: (() -> Void)?
  private let onDetails: (() -> Void)?
  private let shareText: String?
  private let hasFooter: Bool
  private let isStreaming: Bool
  private let live: ActivityLive?
  private let recap: ActivityRecap?
  private let compactSteps: Bool
  private let announcer: StepAnnouncement?
  private let ask: ReplyAskSlot?
  private let onOwnAnswer: (() -> Void)?
  private let sender: String?
  private let chat: MemoChat?
  private let isStopped: Bool
  private let footer: Footer

  /// - Parameters:
  ///   - textRole: The body size of the reply (`MessageContentView`): the iPhone's 16 pt `.callout`, the Mac passes `.footnote`.
  ///   - isStreaming: The markdown grows; the content view buffers and stabilizes it.
  ///   - live: The steps of the turn that still works, above the text it streams.
  ///   - recap: The quiet line above a finished reply: what the turn did, which opens the list of steps.
  ///   - compactSteps: The Mac's smaller text for both.
  ///   - hasFooter: `false` when the footer builds nothing (an `if` that did not hold): no hairline, no empty row.
  ///   - ask: What stands for the reply's question, and `onOwnAnswer` its "Own answer" (`MessageContentView`).
  ///   - sender: The name of the agent whose post this is: one small line above the bubble names it with the time, and the bubble
  ///     carries no time of its own. `nil` for Hermes' own answers.
  ///   - chat: The chat the post came from: one line under the sender line with its title, which opens it.
  ///   - isStopped: The owner stopped the answer: a quiet line above the text, alone when there is none.
  public init(
    markdown: String, time: String, mermaid: [Int: MermaidAsset] = [:],
    artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:], identifier: String = "thread.turn.assistant",
    textRole: Theme.TextRole = .callout, onOpenImage: @escaping (CGImage) -> Void = { _ in },
    onCopy: (() -> Void)? = nil, onDetails: (() -> Void)? = nil, isStreaming: Bool = false,
    live: ActivityLive? = nil, recap: ActivityRecap? = nil, compactSteps: Bool = false,
    announcer: StepAnnouncement? = nil, ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil,
    sender: String? = nil, chat: MemoChat? = nil, isStopped: Bool = false, shareText: String? = nil,
    hasFooter: Bool = true,
    @ViewBuilder footer: () -> Footer
  ) {
    self.chat = chat
    self.sender = sender
    self.isStopped = isStopped
    self.markdown = markdown
    self.time = time
    self.mermaid = mermaid
    self.artifacts = artifacts
    self.identifier = identifier
    self.textRole = textRole
    self.onOpenImage = onOpenImage
    self.onCopy = onCopy
    self.onDetails = onDetails
    self.shareText = shareText
    self.isStreaming = isStreaming
    self.live = live
    self.recap = recap
    self.compactSteps = compactSteps
    self.announcer = announcer
    self.ask = ask
    self.onOwnAnswer = onOwnAnswer
    self.hasFooter = hasFooter
    self.footer = footer()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.bubbleCaptionGap) {
      if let sender { senderLine(sender) }
      if let chat, let url = URL(string: chat.url) { chatLine(chat.title, url: url) }
      ChatBubble(
        side: .assistant, time: sender == nil ? time : "", onCopy: onCopy, onDetails: onDetails, shareText: shareText,
        hasFooter: hasFooter
      ) {
        VStack(alignment: .leading, spacing: Theme.Spacing.cozy) {
          if let live { LiveStepsView(live: live, compact: compactSteps, announcer: announcer) }
          if let recap, !recap.isEmpty { ActivityRecapView(recap: recap, compact: compactSteps) }
          if isStopped {
            Text("Stopped", bundle: #bundle, comment: "Quiet line above an answer the user stopped")
              .irisThemeFont(compactSteps ? .caption : .footnote)
              .foregroundStyle(Theme.Ink.muted)
              .accessibilityIdentifier("thread.turn.stopped")
          }
          if !isStopped || !markdown.isEmpty {
            MessageContentView(
              markdown: markdown, isStreaming: isStreaming, mermaid: mermaid, artifacts: artifacts, textRole: textRole,
              ask: ask, onOwnAnswer: onOwnAnswer, onOpenImage: onOpenImage)
          }
        }
      } footer: {
        footer
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      sender.map { Text(verbatim: $0) } ?? Text("Iris", bundle: #bundle, comment: "Who spoke a turn in a thread")
    )
    .accessibilityIdentifier(identifier)
  }

  /// "Berichte · 09:30" above a post's bubble: who sent it and when.
  private func senderLine(_ name: String) -> some View {
    Text(verbatim: time.isEmpty ? name : "\(name) · \(time)")
      .irisThemeFont(.caption, weight: .semibold)
      .foregroundStyle(Theme.Ink.muted)
      .padding(.horizontal, Theme.Spacing.bubbleCaptionInset)
      .accessibilityIdentifier("thread.turn.sender")
  }

  private func chatLine(_ title: String, url: URL) -> some View {
    Link(destination: url) {
      HStack(spacing: Theme.Spacing.hair) {
        Text(verbatim: title).lineLimit(1)
        Image(systemName: "arrow.up.right").accessibilityHidden(true)
      }
      .irisThemeFont(.caption)
    }
    .padding(.horizontal, Theme.Spacing.bubbleCaptionInset)
    .accessibilityIdentifier("thread.turn.chat")
  }
}

extension AssistantTurnView where Footer == EmptyView {
  public init(
    markdown: String, time: String, mermaid: [Int: MermaidAsset] = [:],
    artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:], identifier: String = "thread.turn.assistant",
    textRole: Theme.TextRole = .callout, onOpenImage: @escaping (CGImage) -> Void = { _ in },
    onCopy: (() -> Void)? = nil, onDetails: (() -> Void)? = nil, isStreaming: Bool = false,
    live: ActivityLive? = nil, recap: ActivityRecap? = nil, compactSteps: Bool = false,
    announcer: StepAnnouncement? = nil, ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil,
    sender: String? = nil, chat: MemoChat? = nil, isStopped: Bool = false, shareText: String? = nil
  ) {
    self.init(
      markdown: markdown, time: time, mermaid: mermaid, artifacts: artifacts, identifier: identifier,
      textRole: textRole,
      onOpenImage: onOpenImage, onCopy: onCopy, onDetails: onDetails, isStreaming: isStreaming, live: live,
      recap: recap, compactSteps: compactSteps, announcer: announcer, ask: ask, onOwnAnswer: onOwnAnswer,
      sender: sender, chat: chat, isStopped: isStopped, shareText: shareText, hasFooter: false,
      footer: { EmptyView() })
  }
}
