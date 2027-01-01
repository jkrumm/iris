import SwiftUI

/// A run of a user's turn: their own words, or the material another app handed over, which the memo carries with "> " before
/// every line (IrisCore's `MaterialQuote`). Only the drawing reads the marks; Copy and Share keep the memo's text.
struct TurnBlock: Equatable {
  var isQuote: Bool
  var text: String

  /// `text` split into its runs, quoted ones without their marks. A text without a quote is one run, exactly as it is; around a
  /// quote the blank lines between two runs are dropped, as the blocks have a gap of their own.
  static func blocks(of text: String) -> [TurnBlock] {
    var runs: [(isQuote: Bool, lines: [Substring])] = []
    for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let isQuote = line == ">" || line.hasPrefix("> ")
      let content = isQuote ? line.dropFirst(2) : line
      if runs.last?.isQuote == isQuote {
        runs[runs.count - 1].lines.append(content)
      } else {
        runs.append((isQuote, [content]))
      }
    }
    guard runs.contains(where: \.isQuote) else { return [TurnBlock(isQuote: false, text: text)] }
    return runs.compactMap { run in
      let isBlank: (Substring) -> Bool = { $0.allSatisfy(\.isWhitespace) }
      let lines = run.lines.drop(while: isBlank).reversed().drop(while: isBlank).reversed()
      return lines.isEmpty ? nil : TurnBlock(isQuote: run.isQuote, text: lines.joined(separator: "\n"))
    }
  }
}

/// One run of a user's turn: their words in primary ink, material quieter behind an accent rule like a quote in an answer.
struct TurnBlockText: View {
  private static let ruleWidth: CGFloat = 3
  let block: TurnBlock
  let role: Theme.TextRole
  var lineLimit: Int?

  var body: some View {
    Text(verbatim: block.text)
      .themeFont(role)
      .foregroundStyle(block.isQuote ? Theme.Ink.secondary : Theme.Ink.primary)
      .textSelection(.enabled)
      .lineLimit(lineLimit)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, block.isQuote ? Theme.Spacing.md : 0)
      .overlay(alignment: .leading) {
        if block.isQuote { Theme.Accent.tint.frame(width: Self.ruleWidth) }
      }
  }
}
