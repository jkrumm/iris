import CoreGraphics
import SwiftUI

/// An artifact fence of a reply, inline: a preview card (`ArtifactPreviewCard`: title, content clipped to a preview, one tap opens
/// the viewer). A fence the server stored nothing for is code.
struct ArtifactBlockView: View {
  let kind: ArtifactBlock.Kind
  let source: String
  let asset: ArtifactAsset?
  let textRole: Theme.TextRole

  var body: some View {
    if let asset {
      ArtifactPreviewCard(asset: asset, source: source, textRole: textRole)
    } else {
      MarkdownBlockView(text: source, textRole: textRole)
    }
  }
}

/// A pin's content inline as one island with no frame of its own (the pin's card is the frame, its header opens the viewer): live
/// while it is on screen and within the conversation's budget, else the snapshot it left. A failed or refused file is its fence as
/// code with a retry.
struct IslandArtifactCard: View {
  let asset: ArtifactAsset
  let source: String
  let textRole: Theme.TextRole
  /// What the card around the island is headed with: the page keeps its title unless this already says it.
  let heading: String
  @Environment(\.artifactStore) private var store
  @Environment(\.artifactIslandBudget) private var budget
  @Environment(\.colorScheme) private var colorScheme
  @State private var isRefused = false

  private var islandID: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }

  var body: some View {
    content
      .task(id: asset.ref) { await store?.load(asset.ref) }
      .onChange(of: asset.ref) { _, _ in isRefused = false }
  }

  @ViewBuilder private var content: some View {
    switch store?.phase(for: asset.ref) ?? .failed {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity)
        .frame(height: ArtifactHeightCache.height(for: islandID) ?? ArtifactIsland.placeholderHeight)
    case .failed:
      ArtifactFallbackView(source: source, textRole: textRole) { retry() }
    case .loaded(let data):
      if !isRefused, let artifact = ArtifactContent(asset: asset, data: data, scheme: colorScheme) {
        ArtifactIslandContent(
          asset: asset, artifact: artifact,
          isTitled: asset.ownTitle == heading.trimmingCharacters(in: .whitespacesAndNewlines), isRefused: $isRefused
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifact.card.show")
      } else {
        ArtifactFallbackView(source: source, textRole: textRole) { retry() }
      }
    }
  }

  private func retry() {
    isRefused = false
    Task { await store?.retry(asset.ref) }
  }
}

/// The live island of a loaded artifact with no frame: its web view while the conversation's budget lets it hold one, else the
/// snapshot it left. `onHeight` hears the page's measured height.
///
/// The shown/not-shown tracking sits on a container that stays when the island and its stand-in trade places, never on the view the
/// swap replaces.
struct ArtifactIslandContent: View {
  let asset: ArtifactAsset
  let artifact: ArtifactContent
  /// The host shows the artifact's title itself.
  let isTitled: Bool
  @Binding var isRefused: Bool
  var onHeight: (CGFloat) -> Void = { _ in }
  @Environment(\.artifactIslandBudget) private var budget
  @Environment(\.colorScheme) private var colorScheme
  /// This view's own reports to the budget (a rebuilt card is a new view with a new one).
  @State private var viewer = UUID()

  private var islandID: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }
  private var snapshotID: String { "\(islandID)/\(colorScheme == .dark ? "dark" : "light")" }

  var body: some View {
    ZStack(alignment: .top) {
      if budget?.showsWebView(islandID, snapshotKey: snapshotID) ?? true {
        ArtifactWebView(
          entry: artifact.entry, payloadJSON: artifact.payloadJSON ?? "null", id: islandID,
          bare: true, titled: isTitled, onHeight: onHeight, onRefused: { isRefused = true },
          onSnapshot: { [snapshotID] image in budget?.store(image, for: snapshotID) }
        )
        // The page learns it once, at document start.
        .id(isTitled)
      } else {
        standIn
      }
    }
    // Appearing counts as shown (a host without a scroll view never reports scroll visibility); the scroll view corrects it.
    .onAppear { budget?.setVisible(islandID, true, viewer: viewer, from: "appear:") }
    .onScrollVisibilityChange(threshold: 0.01) { budget?.setVisible(islandID, $0, viewer: viewer, from: "scroll:") }
    .onDisappear { budget?.setVisible(islandID, false, viewer: viewer, from: "disappear:") }
  }

  /// The snapshot of the island at its last height; an island is stood in for only once it has one.
  @ViewBuilder private var standIn: some View {
    let height = ArtifactHeightCache.height(for: islandID) ?? ArtifactIsland.placeholderHeight
    if let image = budget?.snapshot(for: snapshotID) {
      Image(decorative: image, scale: 1)
        .resizable()
        .scaledToFit()
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: height, alignment: .top)
        .accessibilityIdentifier("artifact.snapshot")
    }
  }
}

extension ArtifactAsset {
  /// The artifact's title as a head shows it; `nil` when it has none.
  var ownTitle: String? {
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? nil : trimmed
  }
}

public enum ArtifactLabels {
  /// "Markdown · 1 KB": the format's name (never localized) and the file size.
  static func detail(for asset: ArtifactAsset) -> String {
    let format =
      switch (asset.kind, asset.format) {
      case (.show, _): "JSON"
      case (.doc, .html): "HTML"
      case (.doc, _): "Markdown"
      }
    guard asset.bytes > 0 else { return format }
    return "\(format) · \(Int64(asset.bytes).formatted(.byteCount(style: .file)))"
  }

  /// The artifact's own title, else a name for its kind.
  public static func title(for asset: ArtifactAsset) -> String {
    if let title = asset.ownTitle { return title }
    if asset.isFactoryCard {
      return String(
        localized: "Factory document", bundle: #bundle, comment: "Title of a factory document card with no title")
    }
    switch asset.kind {
    case .show:
      return String(
        localized: "Artifact", bundle: #bundle, comment: "Title of an untitled chart or table artifact")
    case .doc:
      return String(
        localized: "Document", bundle: #bundle, comment: "Title of an untitled document artifact in a reply")
    }
  }
}

/// The fence as code, with a retry under it: a file that did not load or that the renderer refused.
struct ArtifactFallbackView: View {
  let source: String
  let textRole: Theme.TextRole
  let retry: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      MarkdownBlockView(text: source, textRole: textRole)
      Button(action: retry) {
        Label {
          Text("Could not show this. Tap to retry.", bundle: #bundle, comment: "Under an artifact shown as code")
        } icon: {
          Image(systemName: "arrow.clockwise")
        }
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
        .frame(minHeight: Theme.Spacing.tapTarget, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("artifact.retry")
    }
  }
}

/// Presents the viewer over the screen: full screen on iOS, a sheet on the Mac when no window opener is set.
struct ArtifactViewerPresentation: ViewModifier {
  @Binding var presented: ArtifactViewerRequest?
  @Environment(\.artifactStore) private var store

  func body(content: Content) -> some View {
    #if os(iOS)
      content.fullScreenCover(item: $presented) { request in
        ArtifactViewer(request: request).environment(\.artifactStore, store)
      }
    #else
      content.sheet(item: $presented) { request in
        ArtifactViewer(request: request).environment(\.artifactStore, store)
      }
    #endif
  }
}

extension ArtifactViewerRequest: Identifiable {
  public var id: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }
}
