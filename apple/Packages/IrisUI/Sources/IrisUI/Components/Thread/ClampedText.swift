import SwiftUI

/// A long text folded to what is worth reading first, with a Show full message / Show less button. The text is folded only when it
/// runs past `lineLimit` lines (a hidden copy of each of its runs, measured at full height, tells); then it shows the `gist` when
/// there is one, else its first `lineLimit` lines, counted across its runs. The bubble is one view whichever it shows, so the gist
/// arriving later swaps the content in place (animated) and keeps an expansion the reader already made.
///
/// A text that fits has neither gist nor button. The gist is not selectable, so a long press reaches the bubble's Copy, which
/// copies the full text.
struct ClampedText: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let blocks: [TurnBlock]
  let gist: String?
  let role: Theme.TextRole
  let lineLimit: Int
  @State private var isExpanded: Bool
  @State private var lineHeight: CGFloat = 0
  @State private var heights: [Int: CGFloat] = [:]

  init(text: String, gist: String? = nil, role: Theme.TextRole, lineLimit: Int, startsExpanded: Bool = false) {
    _isExpanded = State(initialValue: startsExpanded)
    blocks = TurnBlock.blocks(of: text)
    let trimmed = gist?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.gist = trimmed?.isEmpty == false ? trimmed : nil
    self.role = role
    self.lineLimit = lineLimit
  }

  /// The lines of each run at the width the bubble gives it; `nil` before all are measured.
  private var lineCounts: [Int]? {
    let measured = blocks.indices.compactMap { heights[$0] }
    guard lineHeight > 0, measured.count == blocks.count else { return nil }
    return measured.map { Int(($0 / lineHeight).rounded()) }
  }

  /// Before the first measure the text is taken to be long when it has a gist (the server writes one only for a long
  /// transcript), so the common case does not flash the whole text and fold it a frame later.
  private var fits: Bool {
    lineCounts.map { $0.reduce(0, +) <= lineLimit } ?? (gist == nil)
  }

  private var shownGist: String? { isExpanded || fits ? nil : gist }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      shown
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { measures }
        .basaltAnimation(.snappy, value: shownGist != nil)
      if isExpanded || !fits {
        Button {
          // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
          withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { isExpanded.toggle() }
        } label: {
          Group {
            if isExpanded {
              Text("Show less", bundle: #bundle, comment: "Collapses a long transcript to its gist or first lines")
            } else {
              Text(
                "Show full message", bundle: #bundle,
                comment: "Expands a long transcript that is folded to its gist or its first lines")
            }
          }
          .themeFont(.footnote, weight: .semibold)
          .foregroundStyle(Theme.Accent.tint)
          .frame(minHeight: Theme.Spacing.tapTarget, alignment: .leading)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail.transcript.more")
      }
    }
  }

  @ViewBuilder private var shown: some View {
    if let shownGist {
      VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
        Text("Summary", bundle: #bundle, comment: "Label over the short gist a long transcript is folded to")
          .themeFont(.caption, weight: .semibold)
          .foregroundStyle(Theme.Ink.secondary)
        Text(verbatim: shownGist)
          .themeFont(role)
          .foregroundStyle(Theme.Ink.primary)
          .accessibilityIdentifier("thread.turn.gist")
      }
    } else {
      VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
        ForEach(Array(shownLimits.enumerated()), id: \.offset) { index, limit in
          TurnBlockText(block: blocks[index], role: role, lineLimit: limit)
        }
      }
    }
  }

  /// The line limit of each run that shows: all of them whole when expanded, else what is left of `lineLimit` after the runs
  /// above, and no run once nothing is left.
  private var shownLimits: [Int?] {
    if isExpanded { return blocks.map { _ in nil } }
    var left = lineLimit
    var limits: [Int?] = []
    for index in blocks.indices where left > 0 {
      limits.append(left)
      left -= lineCounts?[index] ?? 0
    }
    return limits
  }

  /// One line and each run at full height, at the width the bubble gives it.
  private var measures: some View {
    ZStack {
      Text(verbatim: "X")
        .themeFont(role)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { lineHeight = $0 })
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        TurnBlockText(block: block, role: role)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { heights[index] = $0 })
      }
    }
    .hidden()
  }
}
