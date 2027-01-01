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

/// How a settled row is laid out: a chat is its title and its time; a transcript is its title and, under it, its time and length.
public enum HistoryRowLayout: Equatable {
  case standard
  /// `duration` is the audio length after the time; `showsGlyph` puts the small text glyph before the title (a list that holds both kinds).
  case transcript(duration: String?, showsGlyph: Bool)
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
  private let replyNotSent: Bool
  private let layout: HistoryRowLayout
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// - Parameters:
  ///   - kindBadge: Names the kind of a search hit ("Chat", "Transcript"), because a search covers both.
  ///   - isUnread: A finished answer nobody has opened: the one dot a settled row can carry.
  ///   - replyNotSent: A reply written here could not be sent: the row says so in place of its secondary line.
  ///   - layout: `.transcript` applies to a settled row only; a running or failed one keeps its status line.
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
    isUnread: Bool = false,
    replyNotSent: Bool = false,
    layout: HistoryRowLayout = .standard
  ) {
    self.layout = layout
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
    self.replyNotSent = replyNotSent
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
      if case .transcript(let duration, let showsGlyph) = layout, isSettled {
        transcriptLines(duration: duration, showsGlyph: showsGlyph)
      } else {
        if isSettled { settledLines } else { activeLines }
        if replyNotSent {
          replyNotSentText
        } else if let secondary {
          secondaryText(secondary)
        }
      }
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

  /// A transcript is two tight lines: the title in one line (wrapping only at accessibility sizes), and under it the time and
  /// length in caption size with the row's marks. Copy is not part of the row: `HistoryRowCell` puts it beside the link.
  @ViewBuilder private func transcriptLines(duration: String?, showsGlyph: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.snug) {
      if showsGlyph {
        Image(systemName: "text.alignleft")
          .themeFont(.caption, weight: .semibold)
          .foregroundStyle(Theme.Ink.muted)
          .accessibilityHidden(true)
      }
      Text(verbatim: headline)
        .themeFont(.callout, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
        .truncationMode(.tail)
    }
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.snug) {
      Text(verbatim: ([kindBadge, timeText, duration].compactMap { $0 }).joined(separator: " · "))
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.muted)
      glyphs
    }
  }

  private var replyNotSentText: some View {
    Text("Reply not sent", bundle: #bundle, comment: "History row of a chat with a typed reply that could not be sent")
      .themeFont(.footnote, weight: .semibold)
      .foregroundStyle(Theme.Status.bad)
  }

  private func secondaryText(_ text: String) -> some View {
    Text(verbatim: text)
      .themeFont(.footnote)
      .foregroundStyle(Theme.Ink.muted)
      .lineLimit(1)
      .truncationMode(.tail)
  }

  /// The trailing marks and the time; they sit beside the status when it fits, under it when it does not. Every one is caption
  /// size in every state: a mark has no font of its own, so it would take the body size in a row without a status line.
  @ViewBuilder private var marks: some View {
    if hasPictures {
      Image(systemName: "photo")
        .themeFont(.caption)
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
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityHidden(true)
    }
    if isFavorite { favoriteMark }
    if isDone { doneMark }
    Text(verbatim: timeText)
      .themeFont(.caption)
      .foregroundStyle(Theme.Ink.faint)
      .fixedSize()
  }

  /// The marks a transcript keeps under its title, after the time.
  @ViewBuilder private var glyphs: some View {
    if hasPictures {
      Image(systemName: "photo")
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityHidden(true)
    }
    if isFavorite { favoriteMark }
    if isDone { doneMark }
  }

  private var favoriteMark: some View {
    Image(systemName: "star.fill")
      .themeFont(.caption)
      .foregroundStyle(Theme.Status.warn)
      .accessibilityHidden(true)
  }

  private var doneMark: some View {
    Image(systemName: "checkmark.circle.fill")
      .themeFont(.caption)
      .foregroundStyle(Theme.Status.good)
      .accessibilityHidden(true)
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
          Text(verbatim: "·").accessibilityIdentifier("history.status.separator")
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
            .accessibilityIdentifier("history.status.separator")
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
    if case .transcript(_, true) = layout, isSettled {
      parts.append(
        String(
          localized: "Transcript", bundle: #bundle,
          comment: "VoiceOver value of a History row that is a transcript, where the list also holds chats."))
    }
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

/// The List row insets of a History row: a transcript is two tight lines, so it is padded less. `HistoryView` sets them and the height
/// test measures them.
public enum HistoryListInsets {
  public static let standard = EdgeInsets(
    top: Theme.Spacing.rowVertical, leading: Theme.Spacing.screenMargin, bottom: Theme.Spacing.rowVertical,
    trailing: Theme.Spacing.screenMargin)
  public static let transcript = EdgeInsets(
    top: Theme.Spacing.rowVerticalCompact, leading: Theme.Spacing.screenMargin,
    bottom: Theme.Spacing.rowVerticalCompact, trailing: Theme.Spacing.screenMargin)
}

/// A History row and, for a transcript, its Copy glyph at the right edge, centred on the row. Copy is a button beside the row's link,
/// not inside it, so a tap on it never opens the transcript and VoiceOver reads the row and Copy as two elements. `content` is the
/// row inside its link; the list owns the insets, so the glyph sits on the margin through its 44 pt target.
public struct HistoryRowCell<Content: View>: View {
  private let onCopy: (() async -> Bool)?
  private let content: Content

  /// - Parameter onCopy: Copies and says whether it did: the glyph shows its checkmark only for a copy that happened.
  public init(onCopy: (() async -> Bool)?, @ViewBuilder content: () -> Content) {
    self.onCopy = onCopy
    self.content = content()
  }

  public var body: some View {
    HStack(spacing: 0) {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      if let onCopy { HistoryCopyButton(action: onCopy) }
    }
  }
}

/// The copy glyph of a transcript row: 44 pt target, the glyph on the list margin, a checkmark for a moment after the tap.
struct HistoryCopyButton: View {
  let action: () async -> Bool
  @State private var copied = false
  /// Counts the taps; the copy runs in a task of this id, so a glyph that leaves the screen cancels it.
  @State private var taps = 0
  private static let iconSize: CGFloat = 18
  private static let confirmation = Duration.milliseconds(1500)

  private var label: String {
    copied
      ? String(
        localized: "Copied", bundle: #bundle,
        comment: "VoiceOver label of the copy button on a transcript row right after it copied")
      : String(
        localized: "Copy", bundle: #bundle, comment: "VoiceOver label of the copy button on a transcript row in History"
      )
  }

  var body: some View {
    Button {
      taps += 1
    } label: {
      Image(systemName: copied ? "checkmark" : "doc.on.doc")
        .font(.system(size: Self.iconSize, weight: .regular))
        .foregroundStyle(Theme.Accent.tint)
        .contentTransition(.symbolEffect(.replace))
        .frame(width: Theme.Spacing.tapTarget, height: Theme.Spacing.tapTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    // The glyph, not its 44 pt box, sits on the margin.
    .padding(.trailing, -(Theme.Spacing.tapTarget - Self.iconSize) / 2)
    .accessibilityLabel(label)
    .accessibilityIdentifier("history.row.copy")
    .task(id: taps) {
      guard taps > 0 else { return }
      // A tap during a confirmation cancels it at its sleep: a copy that fails must not leave that checkmark up.
      copied = false
      guard await action(), !Task.isCancelled else { return }
      copied = true
      do { try await Task.sleep(for: Self.confirmation) } catch { return }
      copied = false
    }
    .basaltAnimation(.default, value: copied)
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
