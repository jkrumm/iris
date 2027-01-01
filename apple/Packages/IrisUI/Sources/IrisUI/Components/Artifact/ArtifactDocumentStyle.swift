import Foundation
import ImageIO
import SwiftUI

/// The reading style of a generated HTML document. The web build emits one stylesheet (`web/src/doc/document.css`, bundled as
/// `document.css`) that the page nests under its Markdown too, so both formats read the same: 17 px text, a 68 character line,
/// tables that turn into records on a phone, figures with captions, on basalt-ui's tokens and prose. Its selectors sit in `:where()`
/// (the tokens are `:root` variables), so a document's own CSS wins; the host only puts it in front of the document's head content.
enum ArtifactDocumentStyle {
  static let file = "document.css"
  static let elementID = "iris-doc"

  /// The bundled stylesheet; `nil` when the bundle lacks it.
  static var stylesheet: String? {
    guard let (data, _) = ArtifactSchemeHandler.bundledFile(named: file) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// The document as the island serves it; `nonce` is set when the host put its chart script in.
  struct Served {
    var html: String
    var nonce: String?
  }

  /// The stylesheet in front of the head content, with a viewport when the document names none: without one a phone lays the
  /// page out at desktop width and shrinks it. The island's bridge sets the `--iris-*` variables on `<html>` itself, so
  /// none are written here. A document with a `<pre class="chart">` also gets the bundled renderer, which draws it.
  static func served(_ html: String, locale: Locale = .current) -> Served {
    let styled = stylesheet.map { inject(html, css: $0, extraHead: viewport(for: html)) } ?? html
    guard hasChart(html) else { return Served(html: styled) }
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    let nonce = Data(bytes).base64EncodedString()
    return Served(html: injectCharts(styled, nonce: nonce, locale: ArtifactContent.languageTag(locale)), nonce: nonce)
  }

  /// Whether the document has a `<pre>` with the class `chart`.
  static func hasChart(_ html: String) -> Bool {
    let pre =
      #/
      <pre (?: \s [^>]* )? \s class \s* = \s*
      (?: "(?: [^"]* \s )? chart (?: \s [^"]* )?"
        | '(?: [^']* \s )? chart (?: \s [^']* )?'
        | chart (?= [\s/>] ) )
      /#
    return html.contains(pre.ignoresCase())
  }

  /// Puts the chart script and stylesheet in front of everything but the doctype, so none of the document's own bytes
  /// come before the nonce: they open the head the parser builds. The stylesheet is imported into a layer, so the
  /// document's and the reading style's own rules win.
  static func injectCharts(_ html: String, nonce: String, locale: String) -> String {
    let element =
      #"<script nonce="\#(nonce)" src="\#(ArtifactSchemeHandler.scheme)://\#(ArtifactSchemeHandler.bundledHost)/artifact.js" "#
      + #"data-locale="\#(locale)" defer></script>"#
      + #"<style>@import url("\#(ArtifactSchemeHandler.scheme)://\#(ArtifactSchemeHandler.bundledHost)/chart.css") layer(page);</style>"#
    var result = html
    let doctype = html.prefixMatch(of: /(?:\s|\u{FEFF}|<!--(?:(?!-->)[\s\S])*-->)*<!doctype[^>]*>/.ignoresCase())
    result.insert(contentsOf: element, at: doctype?.range.upperBound ?? result.startIndex)
    return result
  }

  /// The document as a file to hand on: the stylesheet and both colour schemes' variables, so it looks the same in a browser, in the
  /// reader's light or dark mode (`prefers-color-scheme`), with a viewport and a charset when the document names none.
  static func shared(_ html: String) -> String {
    guard let stylesheet else { return html }
    let head = [
      html.contains(/<meta[^>]+charset/.ignoresCase()) ? nil : #"<meta charset="utf-8">"#,
      viewport(for: html),
    ].compactMap { $0 }.joined()
    return inject(html, css: variables + stylesheet, extraHead: head)
  }

  /// The `<meta>` that fits the page to the screen's width; empty when the document names its own viewport.
  static func viewport(for html: String) -> String {
    html.contains(/<meta[^>]+name\s*=\s*["']?viewport/.ignoresCase())
      ? "" : #"<meta name="viewport" content="width=device-width, initial-scale=1">"#
  }

  /// The variables of the light scheme, and the dark ones under `prefers-color-scheme`.
  static var variables: String {
    func declarations(_ scheme: ColorScheme) -> String {
      ArtifactTheme.variables(for: scheme).filter { $0.key != "color-scheme" }.sorted { $0.key < $1.key }
        .map { "\($0.key): \($0.value);" }.joined(separator: " ")
    }
    return """
      :root { color-scheme: light dark; \(declarations(.light)) }
      @media (prefers-color-scheme: dark) { :root { \(declarations(.dark)) } }

      """
  }

  /// Puts `<style id="iris-doc">css</style>` right after the opening `<head>` tag; a document without a head gets it after
  /// `<html>`, one without either after its doctype, or at the very start. `extraHead` goes in front of the style.
  static func inject(_ html: String, css: String, extraHead: String = "") -> String {
    let element = "\(extraHead)<style id=\"\(elementID)\">\n\(css)</style>"
    let openings: [Regex<Substring>] = [
      /<head(?:\s[^>]*)?>/.ignoresCase(), /<html(?:\s[^>]*)?>/.ignoresCase(), /<!doctype[^>]*>/.ignoresCase(),
    ]
    for opening in openings {
      if let match = html.firstMatch(of: opening) {
        var result = html
        result.insert(contentsOf: element, at: match.range.upperBound)
        return result
      }
    }
    return element + html
  }
}

/// The title a document gives itself, for the viewer's header when its fence has none.
enum ArtifactDocumentTitle {
  static func title(for asset: ArtifactAsset, data: Data?) -> String? {
    if let title = asset.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
    guard asset.kind == .doc, let data, let text = String(data: data, encoding: .utf8) else { return nil }
    let found = asset.format == .html ? htmlTitle(text) : markdownTitle(text)
    return found.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The text of the first `<title>`, entities decoded, white space collapsed.
  static func htmlTitle(_ html: String) -> String? {
    guard let match = html.firstMatch(of: /<title[^>]*>([\s\S]*?)<\/title>/.ignoresCase()) else { return nil }
    var text = String(match.1)
    for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// The first ATX heading outside a code fence.
  static func markdownTitle(_ markdown: String) -> String? {
    var fenced = false
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        fenced.toggle()
        continue
      }
      guard !fenced, let match = trimmed.firstMatch(of: /^#{1,6}\s+(.+?)(?:\s+#+)?$/) else { continue }
      return String(match.1)
    }
    return nil
  }
}

/// The picture a tapped `data:image/…` URL holds, for the full-screen view. A format ImageIO cannot read (SVG) gives `nil`.
enum ArtifactImageData {
  static func decode(_ dataURL: String) -> CGImage? {
    guard dataURL.lowercased().hasPrefix("data:image/"), let comma = dataURL.firstIndex(of: ",") else { return nil }
    let header = dataURL[..<comma].lowercased()
    let payload = String(dataURL[dataURL.index(after: comma)...])
    let data =
      header.hasSuffix(";base64") ? Data(base64Encoded: payload) : payload.removingPercentEncoding.map { Data($0.utf8) }
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }
}
