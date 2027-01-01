import CoreGraphics
import SwiftUI

/// The sizes of an artifact preview (`docs/apple-app.md` §Artifact previews).
public enum ArtifactPreviewMetrics {
  /// The tallest the live content of a preview shows; taller content is cut here, under a fade.
  public static let contentHeight: CGFloat = 180
  /// How far above the cut the fade starts.
  static let fadeHeight: CGFloat = 44
  /// A card of a row of several artifacts, and the narrowest one of a grid.
  public static let rowCardWidth: CGFloat = 260
  /// A content that is at most this much taller than the cut shows whole: a sliver of a cut is no reason for a fade.
  static let cutTolerance: CGFloat = 8
}

/// The symbol an artifact shows in its head and in lists: a chart for a show spec, a document or code for a document.
public enum ArtifactGlyph {
  public static func symbolName(show isShow: Bool, isHTML: Bool) -> String {
    if isShow { return "chart.bar" }
    return isHTML ? "chevron.left.forwardslash.chevron.right" : "doc.richtext"
  }

  static func symbolName(for asset: ArtifactAsset) -> String {
    symbolName(show: asset.kind == .show, isHTML: asset.format == .html)
  }
}

/// An artifact in a conversation, as a card: its kind and title in the head and its content under it. A show spec is the live
/// island clipped to `ArtifactPreviewMetrics.contentHeight` with a fade at the cut (content that is shorter shows whole); a document
/// is its title, format and size and its first two lines of text. The whole card is one tap target that opens the viewer (or
/// `onOpen`, which a list that finds the viewer's request itself passes); the island under it takes no touch of its own.
///
/// A show spec that cannot be shown falls back to its fence as code with a retry, exactly as an island did. A factory card
/// (`ArtifactAsset.isFactoryCard`) has no file: it fetches nothing and opens the Console's page, and without a Console address its
/// fence is code.
public struct ArtifactPreviewCard: View {
  private let asset: ArtifactAsset
  private let source: String
  private let textRole: Theme.TextRole
  private let width: CGFloat?
  private let fill: Color
  private let identifier: String?
  private let onOpen: (() -> Void)?

  @Environment(\.artifactStore) private var store
  @Environment(\.openArtifact) private var openArtifact
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.factoryConsole) private var factoryConsole
  @Environment(\.openURL) private var openURL
  @State private var factoryPage: URL?
  @State private var presented: ArtifactViewerRequest?
  @State private var isRefused = false
  /// The height the island reported, before its first report the cached one.
  @State private var measured: CGFloat?

  /// - Parameters:
  ///   - source: The fence as written, shown as code when the file cannot be shown and handed to the viewer.
  ///   - width: A fixed width (a card of a row); `nil` takes the width it is offered.
  ///   - fill: The card's surface; the fade ends in it.
  ///   - identifier: The accessibility identifier of the card, by default `artifact.card.show` or `artifact.card.doc`.
  ///   - onOpen: What a tap does instead of presenting the viewer.
  public init(
    asset: ArtifactAsset, source: String = "", textRole: Theme.TextRole = .callout, width: CGFloat? = nil,
    fill: Color = Theme.Surface.background, identifier: String? = nil, onOpen: (() -> Void)? = nil
  ) {
    self.asset = asset
    self.source = source
    self.textRole = textRole
    self.width = width
    self.fill = fill
    self.identifier = identifier
    self.onOpen = onOpen
  }

  private var islandID: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }
  private var phase: ArtifactStore.Phase { store?.phase(for: asset.ref) ?? .failed }

  public var body: some View {
    Group {
      if asset.isFactoryCard, factoryURL == nil {
        MarkdownBlockView(text: source, textRole: textRole)
      } else if needsFallback {
        ArtifactFallbackView(source: source, textRole: textRole) { retry() }
      } else {
        card
      }
    }
    .frame(width: width)
    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    .task(id: asset.ref) {
      if !asset.isFactoryCard { await store?.load(asset.ref) }
    }
  }

  private var factoryURL: URL? { FactoryPage.url(fence: source, console: factoryConsole) }

  /// A show spec whose file failed to load, is no spec, or that the renderer refused: its fence as code.
  private var needsFallback: Bool {
    // A list that opens the viewer itself (`onOpen`) has no fence to show as code: its card stays and opens whatever the file did.
    guard asset.kind == .show, onOpen == nil else { return false }
    switch phase {
    case .loading: return false
    case .failed: return true
    case .loaded(let data): return isRefused || ArtifactContent(asset: asset, data: data, scheme: colorScheme) == nil
    }
  }

  private var card: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
    // Not a `Button`: its label would merge into one accessibility element and hide the fade and the excerpt from a UI test.
    return VStack(alignment: .leading, spacing: 0) {
      head
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(fill, in: shape)
    .clipShape(shape)
    .overlay { shape.strokeBorder(Theme.Surface.border, lineWidth: 0.5) }
    .contentShape(shape)
    .onTapGesture(perform: open)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: ArtifactLabels.title(for: asset)))
    .accessibilityHint(Text("Opens the artifact", bundle: #bundle, comment: "VoiceOver hint of an artifact preview"))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { open() }
    .accessibilityIdentifier(identifier ?? kindIdentifier)
    .modifier(ArtifactViewerPresentation(presented: $presented))
    .modifier(FactoryPagePresentation(page: $factoryPage))
  }

  private var kindIdentifier: String {
    if asset.isFactoryCard { return "artifact.card.factory" }
    return asset.kind == .show ? "artifact.card.show" : "artifact.card.doc"
  }

  private var head: some View {
    HStack(spacing: Theme.Spacing.snug) {
      Image(systemName: ArtifactGlyph.symbolName(for: asset))
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .accessibilityHidden(true)
      Text(verbatim: ArtifactLabels.title(for: asset))
        .themeFont(.subheadline, weight: .semibold)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(2)
      Spacer(minLength: Theme.Spacing.snug)
      Image(systemName: asset.isFactoryCard ? "arrow.up.right.square" : "arrow.up.left.and.arrow.down.right")
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityHidden(true)
    }
    .padding(.horizontal, Theme.Spacing.cardInsetHorizontal)
    .padding(.vertical, Theme.Spacing.cozy)
  }

  @ViewBuilder private var content: some View {
    switch asset.kind {
    case .show: showContent
    case .doc: if asset.isFactoryCard { factoryContent } else { documentContent }
    }
  }

  private var factoryContent: some View {
    Text("Opens in the Console", bundle: #bundle, comment: "Under the title of a factory document card")
      .themeFont(.caption)
      .foregroundStyle(Theme.Ink.muted)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Spacing.cardInsetHorizontal)
      .padding(.bottom, Theme.Spacing.cozy)
  }

  // MARK: A show spec

  private var fullHeight: CGFloat {
    measured ?? ArtifactHeightCache.height(for: islandID) ?? ArtifactIsland.placeholderHeight
  }

  private var isCut: Bool { fullHeight > ArtifactPreviewMetrics.contentHeight + ArtifactPreviewMetrics.cutTolerance }
  private var shownHeight: CGFloat { isCut ? ArtifactPreviewMetrics.contentHeight : fullHeight }

  @ViewBuilder private var showContent: some View {
    Group {
      if case .loaded(let data) = phase, let artifact = ArtifactContent(asset: asset, data: data, scheme: colorScheme) {
        ArtifactIslandContent(
          asset: asset, artifact: artifact, isTitled: asset.ownTitle != nil, isRefused: $isRefused,
          onHeight: { measured = $0 })
      } else if case .loading = phase {
        ProgressView().frame(maxWidth: .infinity)
      } else {
        Image(systemName: "exclamationmark.triangle")
          .themeFont(.title3)
          .foregroundStyle(Theme.Ink.faint)
          .frame(maxWidth: .infinity)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, Theme.Spacing.cardInsetHorizontal)
    .frame(height: shownHeight, alignment: .top)
    .clipped()
    .overlay(alignment: .bottom) { if isCut { fade } }
    .padding(.bottom, Theme.Spacing.cozy)
    // The card is the tap target: the page under it takes no touch (and, on the Mac, no wheel event).
    .allowsHitTesting(false)
  }

  private var fade: some View {
    LinearGradient(colors: [fill.opacity(0), fill], startPoint: .top, endPoint: .bottom)
      .frame(height: ArtifactPreviewMetrics.fadeHeight)
      .accessibilityIdentifier("artifact.fade")
  }

  // MARK: A document

  @ViewBuilder private var documentContent: some View {
    let excerpt: String? =
      if case .loaded(let data) = phase { ArtifactExcerpt.text(for: asset, data: data) } else { nil }
    VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
      if let excerpt {
        Text(verbatim: excerpt)
          .themeFont(.footnote)
          .foregroundStyle(Theme.Ink.secondary)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          .accessibilityIdentifier("artifact.excerpt")
      }
      Text(verbatim: ArtifactLabels.detail(for: asset))
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.muted)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.Spacing.cardInsetHorizontal)
    .padding(.bottom, Theme.Spacing.cozy)
  }

  // MARK: Actions

  private func open() {
    if let onOpen { return onOpen() }
    if asset.isFactoryCard {
      guard let url = factoryURL else { return }
      #if os(iOS)
        factoryPage = url
      #else
        openURL(url)
      #endif
      return
    }
    let request = ArtifactViewerRequest(asset: asset, source: source)
    if let openArtifact { openArtifact(request) } else { presented = request }
  }

  private func retry() {
    isRefused = false
    Task { await store?.retry(asset.ref) }
  }
}

/// The artifacts of one reply that sit next to each other: a row that scrolls sideways, each card `rowCardWidth` wide, so a reply with
/// three artifacts is one card high.
struct ArtifactPreviewRow: View {
  struct Entry: Identifiable {
    let asset: ArtifactAsset
    let source: String
    var id: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }
  }

  let entries: [Entry]
  let textRole: Theme.TextRole

  var body: some View {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: Theme.Spacing.cozy) {
        ForEach(entries) { entry in
          ArtifactPreviewCard(
            asset: entry.asset, source: entry.source, textRole: textRole, width: ArtifactPreviewMetrics.rowCardWidth)
        }
      }
    }
    .scrollIndicators(.hidden)
    .accessibilityIdentifier("artifact.row")
  }
}

/// The first lines of a document as plain text, for the card of a document: Markdown without its marks, an HTML page without its
/// tags, its style and its head. The document's own title is not repeated.
enum ArtifactExcerpt {
  static let lineCount = 2
  /// How much of a file is read: a document may be 200 KiB and only the start is shown.
  private static let readLimit = 64_000

  static func text(for asset: ArtifactAsset, data: Data) -> String? {
    // swiftlint:disable:next optional_data_string_conversion - the cut may split a character, an excerpt keeps the rest
    let source = String(decoding: data.prefix(readLimit), as: UTF8.self)
    let lines = asset.format == .html ? htmlLines(source) : markdownLines(source)
    let title = asset.title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var kept = lines
    if let first = kept.first, first.lowercased() == title { kept.removeFirst() }
    let excerpt = kept.prefix(lineCount).map { String($0.prefix(200)) }.joined(separator: "\n")
    return excerpt.isEmpty ? nil : excerpt
  }

  static func markdownLines(_ source: String) -> [String] {
    var lines: [String] = []
    var inFence = false
    for raw in source.split(whereSeparator: \.isNewline) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("```") || line.hasPrefix("~~~") {
        inFence.toggle()
        continue
      }
      guard !inFence, !line.isEmpty, !isRule(line) else { continue }
      let plain = plainMarkdown(line)
      if !plain.isEmpty { lines.append(plain) }
    }
    return lines
  }

  private static func isRule(_ line: String) -> Bool {
    line.count >= 3 && line.allSatisfy { "-*_=| :".contains($0) } && line.contains(where: { "-*_=".contains($0) })
  }

  /// One line without its block marker (heading, quote, list bullet or number) and inline marks.
  private static func plainMarkdown(_ line: String) -> String {
    var text = line
    text = text.replacing(#/^#{1,6}\s+/#, with: "")
    text = text.replacing(#/^>\s?/#, with: "")
    text = text.replacing(#/^[-*+]\s+(?:\[[ xX]\]\s+)?/#, with: "")
    text = text.replacing(#/^\d+[.)]\s+/#, with: "")
    text = text.replacing(#/!?\[([^\]]*)\]\([^)]*\)/#) { String($0.output.1) }
    text = text.filter { !"*_`~".contains($0) }
    return text.trimmingCharacters(in: .whitespaces)
  }

  static func htmlLines(_ source: String) -> [String] {
    var text = source
    text = text.replacing(#/(?is)<head\b.*?<\/head>/#, with: "\n")
    text = text.replacing(#/(?is)<style\b.*?<\/style>/#, with: "\n")
    text = text.replacing(#/(?is)<script\b.*?<\/script>/#, with: "\n")
    text = text.replacing(#/(?is)<svg\b.*?<\/svg>/#, with: "\n")
    text = text.replacing(#/(?i)<(?:br|\/p|\/div|\/h[1-6]|\/li|\/tr|\/section|\/article|\/header)\b[^>]*>/#, with: "\n")
    text = text.replacing(#/<[^>]*>/#, with: "")
    for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] {
      text = text.replacing(entity, with: character)
    }
    return text.split(whereSeparator: \.isNewline)
      .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .filter { !$0.isEmpty }
  }
}
