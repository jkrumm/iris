import SwiftUI

/// The status line of a History row (round 2 render): what the memo is doing or where it went.
public enum HistoryRowStatus: Equatable {
  /// A finished memo: `● Kind · duration`.
  case settled(kind: String, dot: Color, duration: String?)
  /// The pipeline is still driving it: `● Kind · Acting ▬▬▬▭▭`, the dashes being one per step, filled as steps finish.
  case inFlight(kind: String, dot: Color, label: String, progress: StepProgress? = nil)
  /// Needs the user (Failed): the coloured state replaces the kind.
  case alert(label: String, color: Color)
  /// The take has not ended, so nothing runs yet: a red dot and the state, no kind.
  case recording(label: String, color: Color)
}

/// One History row: the status line with the time right-aligned, the headline, and one grey secondary line.
/// A done memo is dimmed and carries a check, a favorite carries a star. Plain list row: the List supplies the
/// separators and ``HistoryRowBackground``.
public struct HistoryRow: View {
  private let status: HistoryRowStatus
  private let headline: String
  private let secondary: String?
  private let timeText: String
  private let isDone: Bool
  private let isFavorite: Bool
  private let isThread: Bool
  private let hasPictures: Bool
  private let kindBadge: String?
  private let isUnread: Bool

  /// - Parameters:
  ///   - kindBadge: Names the kind of a search hit ("Chat", "Transcript"), because a search covers both.
  ///   - isUnread: A finished answer nobody has opened: the one dot a settled row can carry.
  public init(
    status: HistoryRowStatus,
    headline: String,
    secondary: String? = nil,
    timeText: String,
    isDone: Bool = false,
    isFavorite: Bool = false,
    isThread: Bool = false,
    hasPictures: Bool = false,
    kindBadge: String? = nil,
    isUnread: Bool = false
  ) {
    self.hasPictures = hasPictures
    self.status = status
    self.headline = headline
    self.secondary = secondary
    self.timeText = timeText
    self.isDone = isDone
    self.isFavorite = isFavorite
    self.isThread = isThread
    self.kindBadge = kindBadge
    self.isUnread = isUnread
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
      if isSettled { settledLines } else { activeLines }
      if let secondary { secondaryText(secondary) }
    }
    .opacity(isDone ? 0.55 : 1)
    .accessibilityElement(children: .combine)
    .accessibilityValue(accessibilityValue)
  }

  private var isSettled: Bool {
    if case .settled = status { true } else { false }
  }

  /// A finished row is the title and the time: no status line, and a dot only for an answer nobody has opened.
  @ViewBuilder private var settledLines: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) {
      if isUnread {
        Dot(color: Theme.Accent.tint)
          .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
      }
      Text(verbatim: headline)
        .themeFont(.callout, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      marks
    }
  }

  /// A row that is running, failed or recording keeps its status line above the title.
  @ViewBuilder private var activeLines: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) {
        statusLine(stacked: false)
        Spacer(minLength: Theme.Spacing.rowColumnGap)
        marks
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        statusLine(stacked: true)
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) { marks }
      }
    }
    .themeFont(.caption)
    Text(verbatim: headline)
      .themeFont(.callout, weight: .semibold)
      .foregroundStyle(Theme.Ink.primary)
      .lineLimit(2)
  }

  private func secondaryText(_ text: String) -> some View {
    Text(verbatim: text)
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
      .lineLimit(1)
      .truncationMode(.tail)
  }

  /// The trailing marks and the time; they sit beside the status when it fits, under it when it does not.
  @ViewBuilder private var marks: some View {
    if hasPictures {
      Image(systemName: "photo")
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityHidden(true)
    }
    if let kindBadge {
      Text(verbatim: kindBadge)
        .themeFont(.caption, weight: .semibold)
        .foregroundStyle(Theme.Ink.muted)
        .fixedSize()
    }
    if isThread {
      Image(systemName: "text.bubble")
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityHidden(true)
    }
    if isFavorite {
      Image(systemName: "star.fill")
        .foregroundStyle(Theme.Status.warn)
        .accessibilityHidden(true)
    }
    if isDone {
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(Theme.Status.good)
        .accessibilityHidden(true)
    }
    Text(verbatim: timeText)
      .foregroundStyle(Theme.Ink.faint)
      .fixedSize()
  }

  /// Stacked, an in-flight label gets a line of its own, so a long word wraps inside the full row width.
  @ViewBuilder private func statusLine(stacked: Bool) -> some View {
    switch status {
    case .settled(let kind, let dot, let duration):
      HStack(spacing: Theme.Spacing.snug) {
        Dot(color: dot)
        Text(verbatim: kind)
          .fontWeight(.semibold)
          .foregroundStyle(Theme.Ink.secondary)
        if let duration {
          Text(verbatim: "·")
          Text(verbatim: duration)
        }
      }
      .foregroundStyle(Theme.Ink.muted)
    case .inFlight(let kind, let dot, let label, let progress):
      if stacked {
        VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
          HStack(spacing: Theme.Spacing.snug) { kindText(kind, dot: dot) }
          HStack(spacing: Theme.Spacing.snug) { labelText(label, progress: progress) }
        }
      } else {
        HStack(spacing: Theme.Spacing.snug) {
          kindText(kind, dot: dot)
          Text(verbatim: "·")
            .foregroundStyle(Theme.Ink.muted)
          labelText(label, progress: progress)
        }
      }
    case .alert(let label, let color), .recording(let label, let color):
      HStack(spacing: Theme.Spacing.snug) {
        Dot(color: color)
        Text(verbatim: label)
          .fontWeight(.semibold)
          .foregroundStyle(color)
      }
    }
  }

  @ViewBuilder private func kindText(_ kind: String, dot: Color) -> some View {
    Dot(color: dot)
    Text(verbatim: kind)
      .fontWeight(.semibold)
      .foregroundStyle(Theme.Ink.secondary)
  }

  @ViewBuilder private func labelText(_ label: String, progress: StepProgress?) -> some View {
    Text(verbatim: label)
      .fontWeight(.semibold)
      .foregroundStyle(Theme.Accent.tint)
    if let progress { StepProgressDashes(progress: progress) }
  }

  private var accessibilityValue: String {
    var parts: [String] = []
    if hasPictures {
      parts.append(
        String(
          localized: "With pictures", bundle: #bundle,
          comment: "VoiceOver value of a History row whose memo was sent with pictures."))
    }
    if isUnread {
      parts.append(
        String(
          localized: "Unread", bundle: #bundle, comment: "VoiceOver value of a History row whose answer nobody opened.")
      )
    }
    if isThread {
      parts.append(
        String(
          localized: "Conversation", bundle: #bundle,
          comment: "VoiceOver value of a History row that opens a chat thread."))
    }
    if isDone {
      parts.append(
        String(
          localized: "Marked done", bundle: #bundle, comment: "VoiceOver value of a History row the user marked done."))
    }
    if isFavorite {
      parts.append(
        String(
          localized: "Favorite", bundle: #bundle, comment: "VoiceOver value of a History row the user favorited."))
    }
    if case .inFlight(_, _, _, let progress?) = status {
      parts.append(
        String(
          localized: "\(progress.completed) of \(progress.total) steps done", bundle: #bundle,
          comment: "VoiceOver value of an in-flight History row: finished steps of all steps."))
    }
    return parts.formatted()
  }
}

/// A transcript row's second line: how long it is, and Copy. It sits under the row's link, not inside it, so Copy is a button of its own
/// and a tap on it never opens the transcript. At a large text size Copy goes under the length instead of wrapping.
public struct HistoryTranscriptFooter: View {
  private let lengthText: String?
  private let onCopy: (() -> Void)?

  public init(lengthText: String?, onCopy: (() -> Void)?) {
    self.lengthText = lengthText
    self.onCopy = onCopy
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) {
        lengthLabel
        Spacer(minLength: Theme.Spacing.rowColumnGap)
        copyButton
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        lengthLabel
        copyButton
      }
    }
  }

  @ViewBuilder private var lengthLabel: some View {
    if let lengthText {
      Text(verbatim: lengthText)
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
    }
  }

  @ViewBuilder private var copyButton: some View {
    if let onCopy {
      Button(action: onCopy) {
        Label {
          Text("Copy", bundle: #bundle, comment: "Button on a transcript row in History: copies the transcript")
        } icon: {
          Image(systemName: "doc.on.doc")
        }
        .themeFont(.footnote, weight: .semibold)
        .foregroundStyle(Theme.Accent.tint)
        .fixedSize()
      }
      .buttonStyle(.borderless)
      .accessibilityIdentifier("history.row.copy")
    }
  }
}

private struct Dot: View {
  let color: Color

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 8, height: 8)
      .accessibilityHidden(true)
  }
}

/// The List row background: the page surface, tinted while the memo needs attention.
public struct HistoryRowBackground: View {
  private let needsAttention: Bool

  public init(needsAttention: Bool) {
    self.needsAttention = needsAttention
  }

  public var body: some View {
    Theme.Surface.background
      .overlay { if needsAttention { Theme.Status.warn.opacity(0.07) } }
  }
}
