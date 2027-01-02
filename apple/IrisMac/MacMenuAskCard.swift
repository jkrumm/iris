import IrisCore
import IrisUI
import SwiftUI

/// The popover's most urgent question as a compact card: sender and age, the question, and its options as buttons. Answering
/// here is the same `AskCardModel` the Agents view uses, so a destructive option asks again in place. More than one open ask
/// adds a line that opens the Agents view.
struct MacMenuAskCard: View {
  let root: MacCompositionRoot
  /// Where the keyboard is in the popover.
  var chosen: MacPanelItem?

  @Environment(\.locale) private var locale

  /// The question the card shows.
  static func card(of root: MacCompositionRoot) -> AskCardModel? {
    root.agents.needsYou.first { $0.ask.state == .open }
  }

  /// Answers the card's question, from a click or from Return. Nothing when the card shows another question by now.
  static func answer(_ option: String, to ask: String, of root: MacCompositionRoot) {
    guard let card = card(of: root), card.ask.id == ask else { return }
    Task {
      await card.choose(option)
      // The popover is no screen that stays: an answer given here does not wait folded in the Agents view.
      card.endVisit()
    }
  }

  var body: some View {
    if let card = Self.card(of: root) {
      TimelineView(.everyMinute) { context in
        content(card, now: context.date)
      }
    }
  }

  private func content(_ card: AskCardModel, now: Date) -> some View {
    let ask = card.ask
    return VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      Text(verbatim: "\(ask.from) · \(AgentsText.age(ask.createdAt, now: now, locale: locale))")
        .macFont(.caption)
        .foregroundStyle(Theme.Ink.muted)
      Text(verbatim: ask.question)
        .macFont(.body, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("mac.menu.ask.card.question")
      VStack(spacing: Theme.Spacing.xs) {
        ForEach(ask.options) { option in optionButton(option, on: card) }
      }
      if card.wasUnsaved {
        Text(
          "Could not save your answer. Try again.",
          comment: "An answer to a question was neither sent nor kept on this Mac"
        )
        .macFont(.caption)
        .foregroundStyle(Theme.Status.bad)
      }
      footer(card)
    }
    .padding(Theme.Spacing.cozy)
    .background(Theme.Surface.panel, in: .rect(cornerRadius: Theme.Spacing.menuRowRadius))
    .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
    .padding(.bottom, Theme.Spacing.snug)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("mac.menu.ask.card")
  }

  private static let confirmTitle = String(
    localized: "Really delete?", comment: "A destructive answer of a question, tapped once: asks again before it sends")

  private func optionButton(_ option: AskOption, on card: AskCardModel) -> some View {
    let confirming = card.phase == .confirming(option: option.id)
    let sending = isSending(option, in: card.phase)
    return Button {
      Self.answer(option.id, to: card.ask.id, of: root)
    } label: {
      HStack(spacing: Theme.Spacing.sm) {
        Text(verbatim: confirming ? Self.confirmTitle : option.label)
          .macFont(.body, weight: .medium)
        Spacer(minLength: 0)
        if sending { ProgressView().controlSize(.small) }
      }
      .foregroundStyle(foreground(option, confirming: confirming))
      .padding(.horizontal, Theme.Spacing.cozy)
      .padding(.vertical, Theme.Spacing.snug)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(fill(option, confirming: confirming), in: .rect(cornerRadius: Theme.Spacing.menuLineRadius))
      .overlay { ring(.answer(ask: card.ask.id, option: option.id)) }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(!isOpen(card.phase))
    .help(option.detail ?? option.label)
    .accessibilityIdentifier("mac.menu.ask.card.option.\(option.id)")
  }

  @ViewBuilder private func footer(_ card: AskCardModel) -> some View {
    let more = root.agents.openCount - 1
    if case .confirming = card.phase {
      Button(String(localized: "Cancel", comment: "Backs out of a destructive answer that asked for confirmation")) {
        card.cancelConfirmation()
      }
      .buttonStyle(.plain)
      .macFont(.caption, weight: .semibold)
      .foregroundStyle(Theme.Ink.secondary)
      .overlay { ring(.cancelAnswer(ask: card.ask.id)) }
      .accessibilityIdentifier("mac.menu.ask.card.cancel")
    } else {
      Button {
        root.showAgents()
      } label: {
        if more > 0 {
          Text(
            "\(more) more · Open Agents",
            comment: "Popover: opens the Agents view; the number is the other open questions")
        } else {
          Text("Open Agents", comment: "Popover: opens the Agents view")
        }
      }
      .buttonStyle(.plain)
      .macFont(.caption, weight: .semibold)
      .foregroundStyle(Theme.Accent.tint)
      .overlay { ring(.openAgents) }
      .help(
        String(localized: "Show every question in the main window", comment: "Tooltip of the popover's Open Agents")
      )
      .accessibilityIdentifier("mac.menu.ask.card.open")
    }
  }

  /// The keyboard's mark on an answer or the card's foot line.
  @ViewBuilder private func ring(_ item: MacPanelItem) -> some View {
    if chosen == item {
      RoundedRectangle(cornerRadius: Theme.Spacing.menuLineRadius).strokeBorder(Theme.Ink.primary, lineWidth: 1.5)
    }
  }

  private func isOpen(_ phase: AskCardPhase) -> Bool {
    switch phase {
    case .open, .confirming: true
    default: false
    }
  }

  private func isSending(_ option: AskOption, in phase: AskCardPhase) -> Bool {
    switch phase {
    case .sending(let choice), .queued(let choice): choice.option == option.id
    default: false
    }
  }

  private func foreground(_ option: AskOption, confirming: Bool) -> Color {
    if option.recommended && !confirming { return Theme.Accent.onFill }
    return option.destructive || confirming ? Theme.Status.bad : Theme.Ink.primary
  }

  private func fill(_ option: AskOption, confirming: Bool) -> Color {
    if confirming { return Theme.Status.bad.opacity(0.14) }
    return option.recommended ? Theme.Accent.fill : Theme.Surface.elevated
  }
}
