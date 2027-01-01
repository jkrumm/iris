import BasaltUI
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

/// A pin's content inline as one page with no frame of its own (the pin's card is the frame, its header opens the viewer): live
/// while it is on screen and the pool has a page for it, else the snapshot it left. A failed or refused file is its fence as
/// code with a retry.
struct IslandArtifactCard: View {
  let asset: ArtifactAsset
  let source: String
  let textRole: Theme.TextRole
  /// What the card around the island is headed with: the page keeps its title unless this already says it.
  let heading: String
  @Environment(\.artifactStore) private var store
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
        .frame(height: ArtifactHeightCache.height(for: islandID) ?? ArtifactHeightCache.placeholder)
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

/// A loaded artifact with no frame: its page while the pool lends it one, else the snapshot it left, else an empty space at its
/// last height. `onHeight` hears the page's measured height.
///
/// The on-screen tracking sits on a container that stays when the page and its stand-in trade places, never on the view the
/// swap replaces.
struct ArtifactIslandContent: View {
  let asset: ArtifactAsset
  let artifact: ArtifactContent
  /// The host shows the artifact's title itself.
  let isTitled: Bool
  @Binding var isRefused: Bool
  var onHeight: (CGFloat) -> Void = { _ in }
  @Environment(\.artifactPagePool) private var injected
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  /// This view's own name in the pool (a rebuilt card is a new view with a new one).
  @State private var viewer = UUID()

  private var pool: ArtifactPagePool { injected ?? .shared }
  private var islandID: String { "\(asset.ref.memoID)/\(asset.ref.assetID)" }
  /// A titled page leaves its own title out, so its picture is another one.
  private var snapshotID: String {
    "\(islandID)/\(colorScheme == .dark ? "dark" : "light")" + (isTitled ? "/titled" : "")
  }
  private var content: ArtifactPageContent {
    ArtifactPageContent(
      entry: artifact.entry, payloadJSON: artifact.payloadJSON, colorScheme: colorScheme, contrast: contrast,
      isTitled: isTitled)
  }

  var body: some View {
    let lease = pool.lease(for: viewer)
    let height = lease?.height ?? ArtifactHeightCache.height(for: islandID) ?? ArtifactHeightCache.placeholder
    Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .overlay(alignment: .top) {
        ZStack(alignment: .top) {
          if lease == nil || lease?.isRevoked == true || lease?.isRendered == false { standIn(height: height) }
          if let lease, !lease.isRevoked { page(of: lease) }
        }
      }
      .clipped()
      .modifier(ArtifactOnScreen { pool.setVisible(viewer, $0) })
      .onAppear { register() }
      .onChange(of: content) { register() }
      .onDisappear { pool.remove(viewer: viewer) }
      .onChange(of: lease?.height) { _, height in if let height { onHeight(height) } }
      .onChange(of: lease?.isRefused == true || lease?.hasFailed == true) { _, refused in
        if refused { isRefused = true }
      }
  }

  private func register() {
    pool.request(viewer: viewer, id: islandID, snapshotKey: snapshotID, content: content)
  }

  /// Out of sight until the page has rendered this card's content: it may still show the card it was lent to before.
  @ViewBuilder private func page(of lease: ArtifactLease) -> some View {
    if let page = lease.page as? ArtifactWebPage {
      WebIslandView(page.island)
        .opacity(lease.isRendered ? 1 : 0)
        .onAppear { pool.mounted(lease) }
        // The next turn: the `WebView` has left the tree by then, and only then may the page go to another one.
        .onDisappear { Task { pool.unmounted(lease) } }
        .id(ObjectIdentifier(lease))
    }
  }

  @ViewBuilder private func standIn(height: CGFloat) -> some View {
    if let image = pool.snapshot(for: snapshotID) {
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

/// Reports whether the view is on screen. Inside a scroll view its geometry says so, both ways: `onAppear` alone does not
/// count, since a conversation builds all its turns at once. Outside one, appearing is being on screen.
private struct ArtifactOnScreen: ViewModifier {
  let changed: (Bool) -> Void
  @State private var isShown = false
  @State private var hasAppeared = false

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: Bool.self, of: Self.isInScrollBounds) { shown in
        isShown = shown
        if hasAppeared { changed(shown) }
      }
      .onAppear {
        hasAppeared = true
        changed(isShown)
      }
      .onDisappear { hasAppeared = false }
  }

  nonisolated private static func isInScrollBounds(_ proxy: GeometryProxy) -> Bool {
    let frame = CGRect(origin: .zero, size: proxy.size)
    let axes: [Axis] = [.vertical, .horizontal]
    return axes.allSatisfy { axis in
      proxy.bounds(of: .scrollView(axis: axis)).map { $0.intersects(frame) } ?? true
    }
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
