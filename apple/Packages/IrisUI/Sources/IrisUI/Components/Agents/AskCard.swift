import IrisCore
import SwiftUI

/// An ask's card on its model: the live card of the Agents tab, the conversation and the Mac window. The age and the fallback
/// line follow the clock by the minute.
public struct AskCard: View {
  private let model: AskCardModel
  private let showsSender: Bool
  private let onOwnAnswer: (() -> Void)?
  private let onDictate: (() -> Void)?
  private let showsKeys: Bool

  /// `onDictate` is the microphone of the "own answer" line; `nil` leaves it out (a screen without voice capture). The rest
  /// is as in `AskCardContent`.
  public init(
    model: AskCardModel, showsSender: Bool = true, showsKeys: Bool = false, onOwnAnswer: (() -> Void)? = nil,
    onDictate: (() -> Void)? = nil
  ) {
    self.model = model
    self.showsSender = showsSender
    self.showsKeys = showsKeys
    self.onOwnAnswer = onOwnAnswer
    self.onDictate = onDictate
  }

  public var body: some View {
    TimelineView(.everyMinute) { context in
      AskCardContent(
        ask: model.ask, phase: model.phase, lostRace: model.lostRace, wasRefused: model.wasRefused,
        wasUnsaved: model.wasUnsaved, now: context.date,
        onChoose: { id in Task { await model.choose(id) } },
        onCancelConfirmation: { model.cancelConfirmation() },
        onSend: { text in
          await model.send(text: text)
          return !model.wasUnsaved
        },
        onDictate: onDictate, showsSender: showsSender, showsKeys: showsKeys, onOwnAnswer: onOwnAnswer)
    }
    .task { await model.load() }
  }
}

/// The ask card as a function of what it shows: no model, so a snapshot or a preview can put it in any phase.
///
/// From the top: sender and age; the question; the context (four lines, then "More"); the attachment as the artifact card; the
/// options; one line "Own answer" in the brand colour, with keyboard and microphone; the line that says what happens without an answer. Answered,
/// lapsed or withdrawn it folds to one line with the sender's outcome under it.
public struct AskCardContent: View {
  private let ask: Ask
  private let phase: AskCardPhase
  private let lostRace: Bool
  private let wasRefused: Bool
  private let wasUnsaved: Bool
  private let now: Date
  private let onChoose: (String) -> Void
  private let onCancelConfirmation: () -> Void
  private let onSend: (String) async -> Bool
  private let onDictate: (() -> Void)?
  private let showsSender: Bool
  private let showsKeys: Bool
  private let onOwnAnswer: (() -> Void)?

  @Environment(\.locale) private var locale
  @Environment(\.timeZone) private var timeZone
  @State private var isTyping = false
  @State private var draft = ""
  @FocusState private var isFocused: Bool

  /// `showsSender: false` is the card inside a conversation: no sender line, and no age on the folded line (the turn has its
  /// time). `onOwnAnswer` replaces the card's own field: "Own answer" then goes to the screen's text field. `showsKeys` marks
  /// the first `Ask.keyedOptionLimit` options with their number key (the Mac window). `onSend` returns false for a text that
  /// reached neither the server nor this device's store: the field takes it back.
  public init(
    ask: Ask, phase: AskCardPhase, lostRace: Bool = false, wasRefused: Bool = false, wasUnsaved: Bool = false,
    now: Date = Date(),
    onChoose: @escaping (String) -> Void = { _ in }, onCancelConfirmation: @escaping () -> Void = {},
    onSend: @escaping (String) async -> Bool = { _ in true }, onDictate: (() -> Void)? = nil, showsSender: Bool = true,
    showsKeys: Bool = false, onOwnAnswer: (() -> Void)? = nil
  ) {
    self.showsSender = showsSender
    self.showsKeys = showsKeys
    self.onOwnAnswer = onOwnAnswer
    self.ask = ask
    self.phase = phase
    self.lostRace = lostRace
    self.wasRefused = wasRefused
    self.wasUnsaved = wasUnsaved
    self.now = now
    self.onChoose = onChoose
    self.onCancelConfirmation = onCancelConfirmation
    self.onSend = onSend
    self.onDictate = onDictate
  }

  public var body: some View {
    Group {
      if isFolded { folded } else { unfolded }
    }
    .irisDetailCard()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ask.card")
  }

  private var isFolded: Bool {
    switch phase {
    case .answered, .lapsed, .withdrawn: true
    case .open, .confirming, .sending, .queued: false
    }
  }

  // MARK: Unfolded

  private var unfolded: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.cardGap) {
      VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
        if showsSender {
          Text(verbatim: "\(ask.from) · \(AgentsText.age(ask.createdAt, now: now, locale: locale))")
            .irisThemeFont(.caption)
            .foregroundStyle(Theme.Ink.muted)
            .accessibilityHidden(true)
        }
        Text(verbatim: ask.question)
          .irisThemeFont(.title3, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityLabel(Text(verbatim: "\(ask.from): \(ask.question)"))
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("ask.question")
      }
      if let context = ask.context, !context.isEmpty { AskContextText(markdown: context) }
      if let attachment = ask.attachment {
        InlineArtifactHost(artifact: attachment, memoID: ask.id, assetID: "attachment", style: .card)
      }
      if !ask.options.isEmpty { options }
      ownAnswer
      if wasRefused {
        Text(
          "The answer was not accepted.", bundle: #bundle,
          comment: "Under an open question: the server refused the answer that was sent"
        )
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
      }
      if wasUnsaved, isOpenForAnswer {
        Text(
          "Could not save your answer. Try again.", bundle: #bundle,
          comment: "Under an open question: the answer was neither sent nor kept on this device"
        )
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Status.bad)
        .accessibilityIdentifier("ask.unsaved")
      }
      fallbackLine
    }
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.optionGap) {
      ForEach(Array(ask.options.enumerated()), id: \.element.id) { position, option in
        VStack(alignment: .leading, spacing: Theme.Spacing.optionGap) {
          AskOptionButton(
            option: option, presentation: presentation(of: option),
            keyHint: showsKeys && position < Ask.keyedOptionLimit ? position + 1 : nil
          ) { onChoose(option.id) }
          if case .confirming(let confirming) = phase, confirming == option.id {
            Button(action: onCancelConfirmation) {
              Text("Cancel", bundle: #bundle, comment: "Backs out of a destructive answer that asked for confirmation")
                .irisThemeFont(.footnote, weight: .semibold)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.tapTarget)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ask.cancel")
          }
        }
      }
    }
  }

  private func presentation(of option: AskOption) -> AskOptionButton.Presentation {
    switch phase {
    case .open: .idle
    case .confirming(let id): id == option.id ? .confirming : .idle
    case .sending(let choice): choice.option == option.id ? .sending : .dimmed
    case .queued(let choice): choice.option == option.id ? .queued : .dimmed
    case .answered, .lapsed, .withdrawn: .dimmed
    }
  }

  // MARK: Own answer

  private var allowsText: Bool { ask.text != .off }
  private var isOpenForAnswer: Bool {
    switch phase {
    case .open, .confirming: true
    default: false
    }
  }
  private var typesByDefault: Bool { onOwnAnswer == nil && ask.text == .required && ask.options.isEmpty }

  /// The words of an answer that is on its way (typed or dictated, no option).
  private var textInFlight: Bool {
    switch phase {
    case .sending(let choice), .queued(let choice): choice.option == nil
    default: false
    }
  }

  @ViewBuilder private var ownAnswer: some View {
    if allowsText, isOpenForAnswer {
      if isTyping || typesByDefault { field } else { ownAnswerLine }
    } else if allowsText, textInFlight {
      HStack(spacing: Theme.Spacing.sm) {
        if case .sending = phase { ProgressView() } else { Image(systemName: "clock") }
        Text("Sending", bundle: #bundle, comment: "An answer kept until the server is reachable, or on its way")
      }
      .irisThemeFont(.footnote, weight: .semibold)
      .foregroundStyle(Theme.Ink.secondary)
      .frame(minHeight: Theme.Spacing.tapTarget)
    }
  }

  /// "Own answer" with the keyboard and the microphone: one line in the brand colour (plan exhibits A and E).
  private var ownAnswerLine: some View {
    HStack(spacing: Theme.Spacing.sm) {
      Text(
        "Own answer", bundle: #bundle,
        comment: "A line under a question's options: type or dictate an answer of your own"
      )
      .irisThemeFont(.footnote, weight: .semibold)
      .foregroundStyle(Theme.Accent.tint)
      Spacer(minLength: 0)
      Button {
        if let onOwnAnswer {
          onOwnAnswer()
        } else {
          isTyping = true
          isFocused = true
        }
      } label: {
        Image(systemName: "keyboard")
          .irisThemeFont(.body)
          .foregroundStyle(Theme.Accent.tint)
          .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Type an answer", bundle: #bundle, comment: "Button: opens the keyboard for an answer of your own")
      )
      .accessibilityIdentifier("ask.type")
      if let onDictate {
        Button(action: onDictate) {
          Image(systemName: "mic")
            .irisThemeFont(.body)
            .foregroundStyle(Theme.Accent.tint)
            .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          Text("Dictate an answer", bundle: #bundle, comment: "Button: records an answer of your own by voice")
        )
        .accessibilityIdentifier("ask.dictate")
      }
    }
  }

  private var field: some View {
    HStack(alignment: .bottom, spacing: Theme.Spacing.sm) {
      TextField(text: $draft, axis: .vertical) {
        Text("Your answer", bundle: #bundle, comment: "Placeholder of the field for an answer of your own")
      }
      .irisThemeFont(.callout)
      .lineLimit(1...4)
      .focused($isFocused)
      .padding(.horizontal, Theme.Spacing.inset)
      .padding(.vertical, Theme.Spacing.cozy)
      .background(Theme.Surface.elevated, in: .rect(cornerRadius: Theme.Radius.control))
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Surface.border, lineWidth: 0.5)
      }
      .accessibilityIdentifier("ask.field")
      Button {
        let text = draft
        draft = ""
        isTyping = false
        Task {
          guard await !onSend(text) else { return }
          draft = text
          isTyping = true
        }
      } label: {
        Image(systemName: "arrow.up.circle.fill")
          .font(.system(size: Theme.Spacing.tapTarget - Theme.Spacing.sm))
          .foregroundStyle(
            draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.Ink.faint : Theme.Accent.fill
          )
          .frame(minWidth: Theme.Spacing.tapTarget, minHeight: Theme.Spacing.tapTarget)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      .accessibilityLabel(Text("Send", bundle: #bundle, comment: "Button: sends the answer of your own"))
      .accessibilityIdentifier("ask.send")
    }
  }

  // MARK: Fallback

  /// What happens without an answer: "Ohne Antwort bis 18:00: Warten".
  @ViewBuilder private var fallbackLine: some View {
    if let fallback = ask.fallback, let label = ask.option(id: fallback.option)?.label {
      Text(
        "Without an answer by \(AgentsText.clock(fallback.at, now: now, locale: locale, timeZone: timeZone)): \(label)",
        bundle: #bundle,
        comment: "Last line of a question: the time its sender stops waiting and the option it then takes"
      )
      .irisThemeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("ask.fallback")
    } else if let expires = ask.expiresAt {
      Text(
        "Expires at \(AgentsText.clock(expires, now: now, locale: locale, timeZone: timeZone))",
        bundle: #bundle, comment: "Last line of a question without a fallback: when it lapses"
      )
      .irisThemeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
      .accessibilityIdentifier("ask.fallback")
    }
  }

  // MARK: Folded

  private var folded: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
        Image(systemName: foldedSymbol)
          .irisThemeFont(.callout)
          .foregroundStyle(foldedColor)
          .accessibilityHidden(true)
        foldedLine
          .irisThemeFont(.callout, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: Theme.Spacing.sm)
        if showsSender {
          Text(verbatim: AgentsText.age(ask.closedAt ?? ask.createdAt, now: now, locale: locale))
            .irisThemeFont(.caption)
            .foregroundStyle(Theme.Ink.muted)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(Text(verbatim: "\(ask.from): \(ask.question)"))
      .accessibilityValue(foldedLine)
      if phase == .answered, lostRace {
        Text(
          "Already answered on another device", bundle: #bundle,
          comment: "Under an answered question: the answer that stands is not the one just given"
        )
        .irisThemeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
      }
      if let outcome = ask.outcome {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
          Image(systemName: AgentsText.symbol(for: outcome.tone))
            .irisThemeFont(.footnote)
            .foregroundStyle(AgentsText.color(for: outcome.tone))
            .accessibilityHidden(true)
          Text(verbatim: outcome.text)
            .irisThemeFont(.footnote)
            .foregroundStyle(Theme.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("ask.outcome")
      }
    }
  }

  private var foldedSymbol: String {
    switch phase {
    case .answered: "checkmark"
    case .lapsed: "clock.badge.xmark"
    default: "arrow.uturn.backward.circle"
    }
  }

  private var foldedColor: Color {
    phase == .answered ? Theme.Status.good : Theme.Ink.muted
  }

  /// "Beantwortet: Deploy now", "Abgelaufen: Wait until tomorrow", "Zurückgezogen".
  private var foldedLine: Text {
    switch phase {
    case .answered:
      Text(
        "Answered: \(answerSummary)", bundle: #bundle,
        comment: "The one line an answered question folds to: what was answered")
    case .lapsed:
      if let label = ask.fallback.flatMap({ ask.option(id: $0.option)?.label }) {
        Text(
          "Expired: \(label)", bundle: #bundle,
          comment: "The one line a lapsed question folds to: the option its sender took")
      } else {
        Text("Expired", bundle: #bundle, comment: "The one line a lapsed question without a fallback folds to")
      }
    default:
      Text("Withdrawn", bundle: #bundle, comment: "The one line a question folds to when its sender took it back")
    }
  }

  private var answerSummary: String {
    guard let answer = ask.answer else { return "" }
    let label = answer.option.flatMap { ask.option(id: $0)?.label ?? $0 }
    return [label, answer.text].compactMap { $0 }.joined(separator: " – ")
  }
}
