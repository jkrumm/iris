import Foundation
import Testing

@testable import IrisUI

/// The parts of an artifact preview with no view: the excerpt of a document card, the row an adjacent run of artifacts makes, and
/// the measures the plan fixes.
@MainActor
struct ArtifactPreviewTests {
  private static func asset(
    _ kind: ArtifactBlock.Kind, index: Int = 0, format: ArtifactAsset.Format? = nil, title: String? = nil
  ) -> ArtifactAsset {
    ArtifactAsset(
      ref: ReplyAssetRef(memoID: "m", assetID: "a-\(kind.rawValue)-\(index)"), kind: kind, index: index, title: title,
      format: format, bytes: 10)
  }

  // MARK: Excerpt

  @Test("A Markdown document shows its first two lines without marks and without its own title")
  func markdownExcerpt() {
    let markdown = """
      # Weekly report

      The week was **calm**: two [reviews](https://example.com) shipped.

      - Spoken memos peaked on Tuesday
      - Typed memos peaked on Friday
      """
    let asset = Self.asset(.doc, format: .markdown, title: "Weekly report")
    #expect(
      ArtifactExcerpt.text(for: asset, data: Data(markdown.utf8))
        == "The week was calm: two reviews shipped.\nSpoken memos peaked on Tuesday")
  }

  @Test("Code fences, rules and block marks never reach the excerpt")
  func markdownSkipsStructure() {
    let markdown = """
      ```sh
      make check
      ```
      ---
      > A quoted line
      1. A numbered line
      """
    let lines = ArtifactExcerpt.markdownLines(markdown)
    #expect(lines == ["A quoted line", "A numbered line"])
  }

  @Test("An HTML document shows its text, not its head, style or tags")
  func htmlExcerpt() {
    let html = """
      <!doctype html><html><head><title>Plan</title><style>p { color: red }</style></head>
      <body><h1>Wochenplan</h1><p>Montag &amp; Dienstag: <b>Bericht</b></p><p>Mittwoch</p></body></html>
      """
    let asset = Self.asset(.doc, format: .html, title: "Wochenplan")
    #expect(ArtifactExcerpt.text(for: asset, data: Data(html.utf8)) == "Montag & Dienstag: Bericht\nMittwoch")
  }

  @Test("A document with no text has no excerpt")
  func emptyExcerpt() {
    let asset = Self.asset(.doc, format: .markdown, title: "Empty")
    #expect(ArtifactExcerpt.text(for: asset, data: Data("# Empty\n".utf8)) == nil)
    #expect(ArtifactExcerpt.text(for: asset, data: Data()) == nil)
  }

  // MARK: The row

  private func items(_ markdown: String, artifacts: [ArtifactAsset]) -> [MessageContentView.LayoutItem] {
    let keyed = Dictionary(uniqueKeysWithValues: artifacts.map { ($0.key, $0) })
    return MessageContentView.layout(MessageBlock.split(markdown).identified, artifacts: keyed)
  }

  private static let chart = "{\"type\":\"callout\",\"tone\":\"info\",\"body\":\"x\"}"

  @Test("Artifacts that sit next to each other are one row; text between them splits it")
  func adjacentArtifactsMakeOneRow() {
    let fence = "```iris-show\n\(Self.chart)\n```"
    let doc = "```iris-doc title=\"Doc\" format=markdown\n# Doc\n```"
    let assets = [Self.asset(.show, index: 0), Self.asset(.show, index: 1), Self.asset(.doc, format: .markdown)]
    let row = items("Intro\n\n\(fence)\n\n\(fence)\n\n\(doc)", artifacts: assets)
    #expect(row.map(\.blocks.count) == [1, 3])
    #expect(row[1].position == 1)

    let split = items("\(fence)\n\nBetween\n\n\(fence)", artifacts: assets)
    #expect(split.map(\.blocks.count) == [1, 1, 1])
  }

  @Test("An artifact the server stored nothing for stays a block of its own")
  func unknownArtifactIsNotInTheRow() {
    let fence = "```iris-show\n\(Self.chart)\n```"
    let result = items("\(fence)\n\n\(fence)", artifacts: [Self.asset(.show, index: 0)])
    #expect(result.map(\.blocks.count) == [1, 1])
  }

  // MARK: Measures

  @Test("The measures are the plan's: 180 pt of content, 260 pt cards")
  func measures() {
    #expect(ArtifactPreviewMetrics.contentHeight == 180)
    #expect(ArtifactPreviewMetrics.rowCardWidth == 260)
  }

  @Test("A document title, else a name for its kind")
  func labels() {
    #expect(ArtifactLabels.title(for: Self.asset(.doc, title: "  Report  ")) == "Report")
    #expect(!ArtifactLabels.title(for: Self.asset(.show)).isEmpty)
    #expect(ArtifactLabels.detail(for: Self.asset(.doc, format: .html)).hasPrefix("HTML · "))
    var unsized = Self.asset(.doc, format: .markdown)
    unsized.bytes = 0
    #expect(ArtifactLabels.detail(for: unsized) == "Markdown")
  }
}
