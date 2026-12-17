import IrisCore
import SwiftUI

/// The answer being worked on: a bubble on Iris's side with `LiveStepsView` in it. It goes away when the streaming reply (or
/// the finished one) takes its place.
public struct ActivityTurnView: View {
  private let live: ActivityLive
  private let compact: Bool
  private let announcer: StepAnnouncer?

  /// - Parameters:
  ///   - compact: The Mac's smaller text.
  ///   - announcer: What VoiceOver was last told, shared with the list's other bubbles.
  public init(live: ActivityLive, compact: Bool = false, announcer: StepAnnouncer? = nil) {
    self.live = live
    self.compact = compact
    self.announcer = announcer
  }

  public var body: some View {
    ChatBubble(side: .assistant, time: "") {
      LiveStepsView(live: live, compact: compact, announcer: announcer)
    }
    // `.contain`, not `.combine`: each row stays an element of its own (for the UI test and VoiceOver's rotor).
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: live.current?.title ?? ""))
    .accessibilityIdentifier("thread.turn.activity")
  }
}

/// What the agent is doing, while it works: a header with the time it has been at it, the last three steps (a glyph for the kind,
/// the title, its detail muted under it and its time), the earlier ones as one line, and a line the agent said between tools as
/// plain text. The running step moves gently (still, with Reduce Motion). VoiceOver hears a new step at most every
/// `AnnouncementPacing.interval` seconds.
public struct LiveStepsView: View {
  private let live: ActivityLive
  private let compact: Bool
  private let announcer: StepAnnouncer?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var ownAnnouncer = StepAnnouncer()

  /// - Parameter announcer: What was last said to VoiceOver, shared by the bubbles of one list; a view without one keeps its own.
  public init(live: ActivityLive, compact: Bool = false, announcer: StepAnnouncer? = nil) {
    self.live = live
    self.compact = compact
    self.announcer = announcer
  }

  public var body: some View {
    let digest = live.digest
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      header
      if digest.hiddenCount > 0 {
        Text(
          "\(digest.hiddenCount) more steps", bundle: #bundle,
          comment: "Line of a running answer: how many earlier steps are not listed"
        )
        .themeFont(compact ? .micro : .caption)
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityIdentifier("thread.turn.activity.more")
      }
      ForEach(digest.rows) { row in
        ActivityStepRow(step: row, compact: compact, listsDetail: true)
          .transition(.opacity)
      }
    }
    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: digest)
    .task(id: live.current?.title) { await announceCurrentStep() }
  }

  private var header: some View {
    HStack(spacing: Theme.Spacing.snug) {
      if let start = live.startedAt {
        Text("Working for", bundle: #bundle, comment: "Header of a running answer, before the elapsed time")
        ElapsedTimerText(start: start, frozenAt: live.timerFrozenAt)
      } else {
        Text("Working…", bundle: #bundle, comment: "Header of a running answer when its start is unknown")
      }
    }
    .themeFont(compact ? .caption : .footnote, weight: .medium)
    .foregroundStyle(Theme.Ink.muted)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("thread.turn.activity.header")
  }

  /// Tells VoiceOver the new step, but not sooner than the pacing allows; a step that comes meanwhile cancels this task and the
  /// next one waits out what is left, so the latest step is the one that is heard.
  private func announceCurrentStep() async {
    guard let title = live.current?.title else { return }
    let announcer = announcer ?? ownAnnouncer
    guard let wait = announcer.wait(for: title, now: Date()) else { return }
    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    guard !Task.isCancelled else { return }
    announcer.said(title, at: Date())
    AccessibilityNotification.Announcement(title).post()
  }
}

/// One step: the glyph of its kind, the title with a count when the same came in a row, the detail muted under it and on the
/// right its time (a failed step says "Failed" instead, in the muted ink: no alarm). A line between tools is plain text.
struct ActivityStepRow: View {
  let step: ActivityStep
  let compact: Bool
  /// Whether the detail line shows (the folded list shows it too; a quiet row may leave it out).
  let listsDetail: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .footnote) private var glyphWidth: CGFloat = 16

  var body: some View {
    if step.isCommentary {
      Text(verbatim: step.title)
        .themeFont(compact ? .footnote : .subheadline)
        .foregroundStyle(Theme.Ink.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("thread.turn.activity.comment")
    } else {
      toolRow
    }
  }

  private var toolRow: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
      glyph
      VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.snug) {
          Text(verbatim: step.title)
            .foregroundStyle(step.state == .running ? Theme.Ink.primary : Theme.Ink.muted)
            .lineLimit(2)
          if step.count > 1 {
            Text(verbatim: "×\(step.count)").foregroundStyle(Theme.Ink.faint).monospacedDigit()
          }
        }
        if listsDetail, let detail = step.detail, !detail.isEmpty {
          Text(verbatim: detail)
            .themeFont(compact ? .micro : .caption)
            .foregroundStyle(Theme.Ink.faint)
            .lineLimit(1)
        }
      }
      Spacer(minLength: Theme.Spacing.sm)
      trailing
    }
    .themeFont(compact ? .caption : .footnote)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("thread.turn.activity.row")
  }

  private var glyph: some View {
    Image(systemName: symbol)
      .foregroundStyle(step.state == .running ? Theme.Accent.tint : Theme.Ink.faint)
      .symbolEffect(.pulse, isActive: step.state == .running && !reduceMotion)
      .frame(width: glyphWidth)
      .accessibilityHidden(true)
  }

  private var symbol: String {
    guard step.state != .failed else { return "exclamationmark.circle" }
    switch step.kind {
    case .terminal: return "terminal"
    case .web: return "globe"
    case .commentary, .other: return "wrench.and.screwdriver"
    }
  }

  @ViewBuilder private var trailing: some View {
    switch step.state {
    case .running:
      EmptyView()
    case .failed:
      Text("Failed", bundle: #bundle, comment: "A step of the agent that did not work")
        .foregroundStyle(Theme.Ink.muted)
    case .done:
      if let seconds = step.seconds {
        Text(verbatim: ActivityText.duration(seconds, locale: locale))
          .foregroundStyle(Theme.Ink.faint)
          .monospacedDigit()
      }
    }
  }
}

/// The one quiet line above a finished reply: what it took ("42 s · 6 steps"), which opens the full list; for a reply from
/// before steps existed the tools it used, with nothing to open.
public struct ActivityRecapView: View {
  private let recap: ActivityRecap
  private let compact: Bool
  @State private var isOpen: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.locale) private var locale

  public init(recap: ActivityRecap, compact: Bool = false) {
    self.recap = recap
    self.compact = compact
    _isOpen = State(initialValue: recap.startsOpen && recap.canOpen)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      if recap.canOpen {
        Button {
          withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { isOpen.toggle() }
        } label: {
          HStack(spacing: Theme.Spacing.snug) {
            line
            Image(systemName: "chevron.right")
              .imageScale(.small)
              .rotationEffect(.degrees(isOpen ? 90 : 0))
              .accessibilityHidden(true)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(
          isOpen
            ? Text("Hides the steps", bundle: #bundle, comment: "VoiceOver hint of the line above an answer, list open")
            : Text(
              "Shows every step", bundle: #bundle,
              comment: "VoiceOver hint of the line above an answer that lists its steps")
        )
        .accessibilityIdentifier("thread.turn.recap")
        if isOpen {
          VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
            ForEach(recap.steps.grouped()) { step in
              ActivityStepRow(step: step, compact: compact, listsDetail: true)
            }
          }
          .transition(.opacity)
          .accessibilityIdentifier("thread.turn.recap.list")
        }
      } else {
        line.accessibilityIdentifier("thread.turn.recap")
      }
    }
    .themeFont(compact ? .caption : .footnote)
    .foregroundStyle(Theme.Ink.muted)
  }

  @ViewBuilder private var line: some View {
    if recap.stepCount > 0, let seconds = recap.seconds {
      Text(
        "\(ActivityText.duration(seconds, locale: locale)) · \(recap.stepCount) steps", bundle: #bundle,
        comment: "Quiet line above a finished answer: how long its steps took, then how many there were")
    } else if recap.stepCount > 0 {
      Text(
        "\(recap.stepCount) steps", bundle: #bundle,
        comment: "Quiet line above a finished answer: how many steps it took")
    } else {
      Text(
        "Hermes used: \(recap.toolNames.joined(separator: ", "))", bundle: #bundle,
        comment: "Details: the tools Hermes ran for the memo, names are data")
    }
  }
}
