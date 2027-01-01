import Foundation
import SwiftUI

/// An ask's context: Markdown, four lines, then "More". Folded it is inline Markdown (bold, italic, code, links) in at most four
/// lines; opened it is the whole Markdown (lists, quotes, code blocks) as a reply renders it.
struct AskContextText: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  static let lineLimit = 4

  let markdown: String
  @State private var isExpanded = false
  @State private var clampedHeight: CGFloat = 0
  @State private var fullHeight: CGFloat = 0

  /// Before the first measure a context of more than three lines of source, or a long one, is taken to run past four lines.
  private var fits: Bool {
    if fullHeight > 0 { return fullHeight <= clampedHeight + 1 }
    return markdown.count < 160 && markdown.split(separator: "\n", omittingEmptySubsequences: false).count <= 3
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if isExpanded {
        MarkdownBlockView(text: markdown, textRole: .callout)
      } else {
        Text(Self.inline(Self.folded(markdown)))
          .themeFont(.callout)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(Self.lineLimit)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background { measures }
      }
      if isExpanded || !fits {
        Button {
          // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
          withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { isExpanded.toggle() }
        } label: {
          Group {
            if isExpanded {
              Text("Less", bundle: #bundle, comment: "Folds a question's context back to four lines")
            } else {
              Text(
                "More", bundle: #bundle,
                comment: "Opens the rest of a question's context, which is folded to four lines")
            }
          }
          .themeFont(.footnote, weight: .semibold)
          .foregroundStyle(Theme.Accent.tint)
          .frame(minHeight: Theme.Spacing.tapTarget, alignment: .leading)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ask.context.more")
      }
    }
  }

  /// The text at full height and clamped to four lines, both at the width the card gives it.
  private var measures: some View {
    ZStack {
      Text(Self.inline(Self.folded(markdown)))
        .themeFont(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { fullHeight = $0 })
      Text(Self.inline(Self.folded(markdown)))
        .themeFont(.callout)
        .lineLimit(Self.lineLimit)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { clampedHeight = $0 })
    }
    .hidden()
  }

  /// The folded preview has no blank lines (a paragraph break would spend one of the four lines on nothing and leave a gap
  /// above "More") and no block markers: inline Markdown does not render a list item, so a "- " would show as typed.
  static func folded(_ markdown: String) -> String {
    markdown.split(separator: "\n", omittingEmptySubsequences: true).map { line in
      let trimmed = line.drop { $0 == " " }
      for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
        return "• " + trimmed.dropFirst(marker.count)
      }
      return String(line)
    }.joined(separator: "\n")
  }

  static func inline(_ markdown: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
  }
}
