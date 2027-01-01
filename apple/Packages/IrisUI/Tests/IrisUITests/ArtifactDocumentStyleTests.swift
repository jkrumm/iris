import Foundation
import SwiftUI
import Testing

@testable import IrisUI

/// The reading stylesheet in front of an HTML document, the file Share hands on, and the title a document gives itself.
@MainActor
struct ArtifactDocumentStyleTests {
  private static let htmlAsset = ArtifactAsset(
    ref: ReplyAssetRef(memoID: "m1", assetID: "a1"), kind: .doc, index: 0, format: .html, bytes: 0)
  private static let markdownAsset = ArtifactAsset(
    ref: ReplyAssetRef(memoID: "m1", assetID: "a2"), kind: .doc, index: 0, format: .markdown, bytes: 0)

  private static func stylesheet() throws -> String {
    try #require(ArtifactDocumentStyle.stylesheet)
  }

  @Test(
    "The bundled stylesheet is the web build's: every selector is a :where() and the host's variables carry fallbacks")
  func bundled() throws {
    let css = try Self.stylesheet()
    #expect(css.contains(":where(body)"))
    #expect(css.contains("max-width: 68ch"))
    #expect(css.contains("calc(17px * var(--iris-doc-scale, 1))"))
    #expect(!css.contains("url("))
  }

  @Test("The stylesheet goes right after <head>, so the document's own head content comes after it")
  func afterHead() throws {
    let css = try Self.stylesheet()
    let html = "<!doctype html><html><head><title>T</title><style>h1{color:red}</style></head><body></body></html>"
    let styled = ArtifactDocumentStyle.inject(html, css: css)
    let sheet = try #require(styled.range(of: "<style id=\"iris-doc\">"))
    let title = try #require(styled.range(of: "<title>"))
    let own = try #require(styled.range(of: "<style>h1{color:red}</style>"))
    let head = try #require(styled.range(of: "<head>"))
    #expect(head.upperBound == sheet.lowerBound)
    #expect(sheet.lowerBound < title.lowerBound)
    #expect(title.lowerBound < own.lowerBound)
  }

  @Test("A head with attributes, upper case or no head at all still gets the stylesheet first")
  func otherShapes() {
    let css = "/*c*/"
    #expect(
      ArtifactDocumentStyle.inject("<HEAD lang=\"en\"><title>T</title>", css: css).contains("lang=\"en\"><style id="))
    #expect(
      ArtifactDocumentStyle.inject("<html lang=\"en\"><body>x</body></html>", css: css)
        .hasPrefix("<html lang=\"en\"><style id=\"iris-doc\">"))
    #expect(
      ArtifactDocumentStyle.inject("<!doctype html><p>x</p>", css: css).hasPrefix("<!doctype html><style id="))
    #expect(ArtifactDocumentStyle.inject("<p>x</p>", css: css).hasPrefix("<style id=\"iris-doc\">"))
    // <header> is not <head>.
    #expect(
      ArtifactDocumentStyle.inject("<html><body><header>x</header></body></html>", css: css)
        .hasPrefix("<html><style id="))
  }

  @Test("The island serves the document with the stylesheet in front of its head content")
  func served() throws {
    let html = "<!doctype html><html><head><title>T</title></head><body><p>x</p></body></html>"
    let answer = ArtifactSchemeHandler.answer(for: URL(string: "iris-artifact://doc/page"), document: html)
    #expect(answer.status == 200)
    let body = try #require(String(data: answer.body, encoding: .utf8))
    #expect(body.contains(try Self.stylesheet()))
    #expect(body.contains("<p>x</p>"))
    #expect(answer.headers["Content-Security-Policy"] == ArtifactSchemeHandler.documentPolicy)
    // A stylesheet that is served adds no script and no network: the policy is the document one, unchanged.
    #expect(!ArtifactSchemeHandler.documentPolicy.contains("script-src"))
    #expect(ArtifactSchemeHandler.documentPolicy.contains("img-src data:"))
  }

  @Test("The shared file carries the stylesheet, both schemes' variables, a viewport and a charset")
  func shared() throws {
    let html = "<!doctype html><html><head><title>T</title></head><body><p>x</p></body></html>"
    let file = ArtifactDocumentStyle.shared(html)
    #expect(file.contains(try Self.stylesheet()))
    #expect(file.contains("@media (prefers-color-scheme: dark)"))
    #expect(file.contains("color-scheme: light dark"))
    // basalt-ui's tokens travel with the file, and it asks for nothing outside itself.
    #expect(file.contains("--basalt-ink:"))
    #expect(!file.contains("url("))
    #expect(file.contains("--iris-ink: \(ArtifactTheme.variables(for: .light)["--iris-ink"] ?? "-")"))
    #expect(file.contains("--iris-ink: \(ArtifactTheme.variables(for: .dark)["--iris-ink"] ?? "-")"))
    #expect(file.contains("name=\"viewport\""))
    #expect(file.contains("charset=\"utf-8\""))
    // A document that names its own viewport and charset keeps them, once.
    let own = "<html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=500\"></head></html>"
    let kept = ArtifactDocumentStyle.shared(own)
    #expect(kept.components(separatedBy: "viewport").count == 2)
    #expect(kept.components(separatedBy: "charset").count == 2)
  }

  @Test("Share writes an HTML document with its stylesheet and leaves Markdown as written")
  func exportedFile() throws {
    let html = "<html><head><title>T</title></head><body><p>x</p></body></html>"
    let url = try ArtifactExport.file(for: Self.htmlAsset, data: Data(html.utf8))
    let written = try String(contentsOf: url, encoding: .utf8)
    #expect(written.contains(try Self.stylesheet()))
    #expect(written.contains("<p>x</p>"))
    let markdown = Data("# Hi".utf8)
    #expect(ArtifactExport.exported(markdown, for: Self.markdownAsset) == markdown)
    let spec = Data("{}".utf8)
    #expect(
      ArtifactExport.exported(
        spec, for: ArtifactAsset(ref: ReplyAssetRef(memoID: "m", assetID: "s"), kind: .show, index: 0, bytes: 2))
        == spec)
  }

  @Test("The viewer's title: the fence's, else the document's own")
  func titles() {
    func title(_ asset: ArtifactAsset, _ text: String) -> String? {
      ArtifactDocumentTitle.title(for: asset, data: Data(text.utf8))
    }
    #expect(
      title(Self.htmlAsset, "<head><title>\n  Week &amp; 50 \n report</title></head>") == "Week & 50 report")
    #expect(title(Self.markdownAsset, "```\n# not this\n```\n\n## Pipeline report ##\n# later") == "Pipeline report")
    #expect(title(Self.markdownAsset, "no heading") == nil)
    #expect(title(Self.htmlAsset, "<p>no title</p>") == nil)
    var named = Self.htmlAsset
    named.title = "From the fence"
    #expect(title(named, "<title>Own</title>") == "From the fence")
    #expect(ArtifactDocumentTitle.title(for: Self.htmlAsset, data: nil) == nil)
  }

  @Test("A tapped data image decodes; SVG, other schemes and garbage do not")
  func imageData() throws {
    let png =
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="
    let image = try #require(ArtifactImageData.decode(png))
    #expect(image.width == 1 && image.height == 1)
    #expect(ArtifactImageData.decode("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg'/>") == nil)
    #expect(ArtifactImageData.decode("https://example.com/p.png") == nil)
    #expect(ArtifactImageData.decode("data:image/png;base64,@@@") == nil)
  }

  @Test("Text sizes are small, default and large, with default 1")
  func textSizes() {
    #expect(ArtifactTextSize.allCases.map(\.scale) == [0.9, 1, 1.2])
    #expect(ArtifactTextSize(rawValue: "unknown") == nil)
  }
}
