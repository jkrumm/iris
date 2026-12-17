import CoreGraphics
import IrisCore
import SwiftUI

/// Iris's answer as a turn of the conversation: a bubble on the panel surface on the left holding the reply as a rendered
/// document, the time under it. A `footer` (the detail's Play reply) sits inside the bubble under the reply; `onCopy` adds Copy and `onDetails` Details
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
  private let hasFooter: Bool
  private let isStreaming: Bool
  private let live: ActivityLive?
  private let recap: ActivityRecap?
  private let compactSteps: Bool
  private let announcer: StepAnnouncement?
  private let ask: ReplyAskSlot?
  private let onOwnAnswer: (() -> Void)?
  private let footer: Footer

  /// - Parameters:
  ///   - textRole: The body size of the reply (`MessageContentView`): the iPhone's 16 pt `.callout`, the Mac passes `.footnote`.
  ///   - isStreaming: The markdown grows; the content view buffers and stabilizes it.
  ///   - live: The steps of the turn that still works, above the text it streams.
  ///   - recap: The quiet line above a finished reply: what the turn did, which opens the list of steps.
  ///   - compactSteps: The Mac's smaller text for both.
  ///   - hasFooter: `false` when the footer builds nothing (an `if` that did not hold): no hairline, no empty row.
  ///   - ask: What stands for the reply's question, and `onOwnAnswer` its "Own answer" (`MessageContentView`).
  public init(
    markdown: String, time: String, mermaid: [Int: MermaidAsset] = [:],
    artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:], identifier: String = "thread.turn.assistant",
    textRole: Theme.TextRole = .callout, onOpenImage: @escaping (CGImage) -> Void = { _ in },
    onCopy: (() -> Void)? = nil, onDetails: (() -> Void)? = nil, isStreaming: Bool = false,
    live: ActivityLive? = nil, recap: ActivityRecap? = nil, compactSteps: Bool = false,
    announcer: StepAnnouncement? = nil, ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil,
    hasFooter: Bool = true, @ViewBuilder footer: () -> Footer
  ) {
    self.markdown = markdown
    self.time = time
    self.mermaid = mermaid
    self.artifacts = artifacts
    self.identifier = identifier
    self.textRole = textRole
    self.onOpenImage = onOpenImage
    self.onCopy = onCopy
    self.onDetails = onDetails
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
    ChatBubble(side: .assistant, time: time, onCopy: onCopy, onDetails: onDetails, hasFooter: hasFooter) {
      VStack(alignment: .leading, spacing: Theme.Spacing.cozy) {
        if let live { LiveStepsView(live: live, compact: compactSteps, announcer: announcer) }
        if let recap, !recap.isEmpty { ActivityRecapView(recap: recap, compact: compactSteps) }
        MessageContentView(
          markdown: markdown, isStreaming: isStreaming, mermaid: mermaid, artifacts: artifacts, textRole: textRole,
          ask: ask, onOwnAnswer: onOwnAnswer, onOpenImage: onOpenImage)
      }
    } footer: {
      footer
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("Iris", bundle: #bundle, comment: "Who spoke a turn in a thread"))
    .accessibilityIdentifier(identifier)
  }
}

extension AssistantTurnView where Footer == EmptyView {
  public init(
    markdown: String, time: String, mermaid: [Int: MermaidAsset] = [:],
    artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:], identifier: String = "thread.turn.assistant",
    textRole: Theme.TextRole = .callout, onOpenImage: @escaping (CGImage) -> Void = { _ in },
    onCopy: (() -> Void)? = nil, onDetails: (() -> Void)? = nil, isStreaming: Bool = false,
    live: ActivityLive? = nil, recap: ActivityRecap? = nil, compactSteps: Bool = false,
    announcer: StepAnnouncement? = nil, ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil
  ) {
    self.init(
      markdown: markdown, time: time, mermaid: mermaid, artifacts: artifacts, identifier: identifier,
      textRole: textRole,
      onOpenImage: onOpenImage, onCopy: onCopy, onDetails: onDetails, isStreaming: isStreaming, live: live,
      recap: recap, compactSteps: compactSteps, announcer: announcer, ask: ask, onOwnAnswer: onOwnAnswer,
      hasFooter: false,
      footer: { EmptyView() })
  }
}
