import BasaltUI
import Foundation

/// What a page answers with: the IrisUI bundle's flat files, and for an HTML document its own page under the name
/// `documentPage`. basalt-swift's `WebIsland` serves it under `iris-artifact://app/<name>`, so nothing loads over the network.
struct ArtifactPageSource: WebIslandPageSource {
  static let scheme = "iris-artifact"
  static let bundledHost = "app"
  static let documentPage = "page"

  /// Bundled pages may run scripts and styles from the island's own origin, never connect anywhere (`connect-src` falls back to `'none'`).
  static let bundledPolicy =
    "default-src 'none'; script-src iris-artifact:; style-src iris-artifact:; img-src iris-artifact: data:; "
    + "font-src iris-artifact:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
  /// Generated documents get inline styles (the document's own and the host's reading stylesheet) and data images, no script at all. A document with charts gets `chartDocumentPolicy`.
  static let documentPolicy =
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'; "
    + "frame-ancestors 'none'"

  /// `documentPolicy` for a document with charts: the one script the host put in, by its nonce, and the bundled chart
  /// stylesheet. A nonce and not the scheme: the document is served from that scheme too and could name itself as a script.
  static func chartDocumentPolicy(nonce: String) -> String {
    "default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline' iris-artifact:; img-src data:; font-src data:; "
      + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
  }

  /// The page's own HTML, `nil` for a bundled page.
  let document: String?

  func response(for name: String) -> WebIslandResponse? {
    if name == Self.documentPage, let document {
      let served = ArtifactDocumentStyle.served(document)
      return WebIslandResponse(
        body: Data(served.html.utf8), contentType: "text/html; charset=utf-8",
        contentSecurityPolicy: served.nonce.map(Self.chartDocumentPolicy) ?? Self.documentPolicy)
    }
    guard let (data, type) = Self.bundledFile(named: name) else { return nil }
    return WebIslandResponse(body: data, contentType: type, contentSecurityPolicy: Self.bundledPolicy)
  }

  static func bundledFile(named name: String) -> (Data, String)? {
    let file = URL(fileURLWithPath: name)
    let (base, ext) = (file.deletingPathExtension().lastPathComponent, file.pathExtension)
    let bundle = #bundle
    guard file.lastPathComponent == name,
      let url = bundle.url(forResource: base, withExtension: ext)
        ?? bundle.url(forResource: base, withExtension: ext, subdirectory: "Artifact"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return (data, contentType(forExtension: ext))
  }

  static func contentType(forExtension ext: String) -> String {
    switch ext.lowercased() {
    case "html": "text/html; charset=utf-8"
    case "js": "text/javascript; charset=utf-8"
    case "css": "text/css; charset=utf-8"
    case "json": "application/json; charset=utf-8"
    case "svg": "image/svg+xml"
    case "png": "image/png"
    default: "application/octet-stream"
    }
  }
}
