import Foundation
import SwiftUI
import WebKit

/// An artifact (chart, stat tiles, a generated document) in a sandboxed web view that sizes itself to its content. Scrolling is off,
/// so touches fall through to the surrounding scroll view.
public struct ArtifactWebView: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL

  private let entry: ArtifactEntry
  private let payloadJSON: String
  private let id: String?
  private let isBare: Bool
  private let isTitled: Bool
  private let openExternal: ((URL) -> Void)?
  private let onHeight: ((CGFloat) -> Void)?
  private let onRefused: (() -> Void)?
  private let onSnapshot: ((CGImage) -> Void)?

  /// Created on first appearance, not in `init`: SwiftUI builds a view value on every parent update and a web page is not cheap.
  @State private var island: ArtifactIsland?

  /// - Parameters:
  ///   - payloadJSON: The JSON the page's `window.iris.render` receives.
  ///   - id: Keys the height cache, so a lazy stack that recycles the view does not make it jump.
  ///   - bare: No frame of its own (no corner clip or border) and none on the page: the host's card is the frame.
  ///   - titled: The host shows the artifact's title itself, so the page leaves its own out.
  ///   - openExternal: Where a tapped link goes; the system opens it when `nil`.
  ///   - onHeight: Called with the measured height whenever it changes.
  ///   - onRefused: Called when the page could not load or its renderer refused the payload (it shows its notice).
  ///   - onSnapshot: Called with an image of the content once a payload has rendered, for a stand-in when the view is gone.
  public init(
    entry: ArtifactEntry, payloadJSON: String = "null", id: String? = nil,
    bare: Bool = false, titled: Bool = false, openExternal: ((URL) -> Void)? = nil,
    onHeight: ((CGFloat) -> Void)? = nil,
    onRefused: (() -> Void)? = nil, onSnapshot: ((CGImage) -> Void)? = nil
  ) {
    self.entry = entry
    self.payloadJSON = payloadJSON
    self.id = id
    isBare = bare
    isTitled = titled
    self.openExternal = openExternal
    self.onHeight = onHeight
    self.onRefused = onRefused
    self.onSnapshot = onSnapshot
  }

  public var body: some View {
    Group {
      if let island {
        ArtifactIslandView(island: island, fixedHeight: true, isFramed: !isBare)
          .onChange(of: island.height) { _, height in onHeight?(height) }
          .onChange(of: colorScheme) { _, scheme in island.setScheme(scheme) }
          .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await island.refreshHeight() }
          }
          .onChange(of: payloadJSON) { _, json in island.render(payloadJSON: json) }
          .onChange(of: island.failure) { _, failure in if failure != nil { onRefused?() } }
          .onChange(of: island.renderCount) { rendered(island) }
      } else {
        Color.clear.frame(
          height: id.flatMap { ArtifactHeightCache.height(for: $0) } ?? ArtifactIsland.placeholderHeight)
      }
    }
    .onAppear { createIslandIfNeeded() }
  }

  /// A payload has rendered: report a refusal, or take the snapshot once a chart has drawn (it measures its box first, so it draws on a later frame).
  private func rendered(_ island: ArtifactIsland) {
    if island.isRefused {
      onRefused?()
      return
    }
    guard let onSnapshot else { return }
    Task {
      try? await Task.sleep(for: .milliseconds(300))
      if let image = await island.snapshot() { onSnapshot(image) }
    }
  }

  /// Captures the environment's action and the caller's closure, never `self`: the island outlives a body and `self` owns the island.
  private var externalOpener: @MainActor (URL) -> Void {
    let custom = openExternal
    let system = openURL
    return { url in
      if let custom {
        custom(url)
      } else {
        system(url)
      }
    }
  }

  private func createIslandIfNeeded() {
    guard island == nil else { return }
    let created = ArtifactIsland(
      entry: entry, payloadJSON: payloadJSON, colorScheme: colorScheme, id: id, bare: isBare, titled: isTitled,
      openExternal: externalOpener)
    island = created
    onHeight?(created.height)
  }
}

/// The web view of one island with the island chrome: transparent, no gestures of its own, rounded with a hairline.
struct ArtifactIslandView: View {
  let island: ArtifactIsland
  /// Inline islands take the measured height; the full-screen one fills what it is given and scrolls.
  let fixedHeight: Bool
  /// Rounded with a hairline; a pin's island sits in the pin's own card and draws neither.
  var isFramed = true

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
    WebView(island.page)
      .webViewContentBackground(.hidden)
      .webViewBackForwardNavigationGestures(.disabled)
      .webViewMagnificationGestures(.disabled)
      .webViewLinkPreviews(.disabled)
      .scrollDisabled(fixedHeight)
      .modifier(InlineScrollPassthrough(isInline: fixedHeight))
      .frame(height: fixedHeight ? island.height : nil)
      .clipShape(isFramed ? shape : RoundedRectangle(cornerRadius: 0))
      .overlay {
        if isFramed { shape.strokeBorder(Theme.Surface.border, lineWidth: 0.5).allowsHitTesting(false) }
      }
  }
}

/// An inline island has nothing to scroll: the Mac hands its vertical wheel and trackpad scrolling to the conversation.
private struct InlineScrollPassthrough: ViewModifier {
  let isInline: Bool

  func body(content: Content) -> some View {
    if isInline {
      content.artifactScrollPassthrough()
    } else {
      content
    }
  }
}
