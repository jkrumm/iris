import Foundation
import SwiftUI

/// What an artifact's file becomes on screen: the page to load and, for the bundled renderer, the JSON its
/// `window.iris.render({artifact, theme, locale, now})` receives (`web/src/payload.ts`).
///
/// A show spec and a markdown document render in the bundled page (`index.html`). An HTML document is served on its own as
/// the island's inline page (`ArtifactEntry.html`): the document CSP forbids its scripts and every load from outside, so it
/// gets no network and no bridge beyond the island's height and theme. The host's chart renderer is the one script it may get.
struct ArtifactContent: Equatable {
  static let rendererPage = "index.html"

  let entry: ArtifactEntry
  /// `nil` for an HTML document (it has no renderer to call).
  let payloadJSON: String?

  /// `nil` when the file cannot be what `asset` says it is (not JSON, not UTF-8): the caller shows the fence as code.
  ///
  /// `locale` and `now` go to the page, which words times in the reader's language relative to `now` ("in 2 h"). `now` is cut
  /// to the minute so the payload, which the views compare to decide on a re-render, changes at most once a minute.
  init?(asset: ArtifactAsset, data: Data, scheme: ColorScheme, locale: Locale = .current, now: Date = Date()) {
    switch asset.kind {
    case .show:
      guard let spec = try? JSONSerialization.jsonObject(with: data), spec is [String: Any] else { return nil }
      let artifact: [String: Any] = ["kind": "show", "spec": spec]
      guard let json = Self.json(Self.payload(artifact, scheme: scheme, locale: locale, now: now)) else { return nil }
      entry = .bundled(Self.rendererPage)
      payloadJSON = json
    case .doc:
      guard let content = String(data: data, encoding: .utf8) else { return nil }
      if asset.format == .html {
        entry = .html(content)
        payloadJSON = nil
        return
      }
      var artifact: [String: Any] = ["kind": "doc", "format": "markdown", "content": content]
      if let title = asset.title { artifact["title"] = title }
      guard let json = Self.json(Self.payload(artifact, scheme: scheme, locale: locale, now: now)) else { return nil }
      entry = .bundled(Self.rendererPage)
      payloadJSON = json
    }
  }

  private static func payload(_ artifact: [String: Any], scheme: ColorScheme, locale: Locale, now: Date) -> [String:
    Any]
  {
    [
      "artifact": artifact,
      "theme": ["scheme": scheme == .dark ? "dark" : "light"],
      "locale": languageTag(locale),
      "now": instant(now),
    ]
  }

  /// The BCP 47 tag the page's `Intl` takes (`de-DE`), not the ICU identifier (`de_DE`).
  static func languageTag(_ locale: Locale) -> String { locale.identifier(.bcp47) }

  /// `date` as an ISO 8601 instant, cut to the minute.
  static func instant(_ date: Date) -> String {
    let minute = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    return ISO8601DateFormatter().string(from: minute)
  }

  private static func json(_ object: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
}

/// The artifact as a file to hand on (Share): the raw spec or document, named after its title. An HTML document gets the reading
/// stylesheet and both colour schemes' variables, so it looks the same in a browser; Markdown stays as written.
enum ArtifactExport {
  static func fileName(for asset: ArtifactAsset) -> String {
    let title = asset.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let safe = String(
      title.map { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" ? $0 : "-" }
    ).trimmingCharacters(in: .whitespaces)
    let base = safe.isEmpty ? "artifact-\(asset.kind.rawValue)-\(asset.index + 1)" : String(safe.prefix(80))
    return "\(base).\(asset.fileExtension)"
  }

  /// Writes `data` to a fresh temporary file named for `asset` and returns its URL.
  static func file(for asset: ArtifactAsset, data: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "iris-artifacts")
      .appending(path: asset.ref.assetID)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: fileName(for: asset))
    try exported(data, for: asset).write(to: url, options: .atomic)
    return url
  }

  /// What the file holds: `data` itself, except an HTML document, which carries its stylesheet.
  static func exported(_ data: Data, for asset: ArtifactAsset) -> Data {
    guard asset.kind == .doc, asset.format == .html, let html = String(data: data, encoding: .utf8) else { return data }
    return Data(ArtifactDocumentStyle.shared(html).utf8)
  }
}
