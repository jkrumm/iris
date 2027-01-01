import Foundation
import IrisCore
import OSLog
import SwiftUI

/// An ask's attachment or a pin's content shown by the artifact views a reply uses: the content is seeded into a private
/// `ArtifactStore` under a ref of its own, so the existing document card, island, viewer and island budget work unchanged.
struct InlineArtifactHost: View {
  /// `.card`: a document is a titled card that opens the viewer, a show spec an island (an ask's attachment).
  /// `.island(heading:)`: both are rendered in place at their height with no frame, background or corner button of their own: the pin's
  /// card is the frame, and its header opens the viewer through `opens`.
  enum Style {
    case card
    case island(heading: String)
  }

  private let file: InlineArtifactFile?
  private let style: Style
  @Binding private var opens: Bool
  @State private var store: ArtifactStore
  @State private var presented: ArtifactViewerRequest?
  @Environment(\.openArtifact) private var openArtifact
  /// The store of the screen the host sits in (the Mac's artifact window reads it), not the private one below.
  @Environment(\.artifactStore) private var hostStore

  /// - Parameter opens: Set to `true` to open the artifact in the viewer (the host resets it).
  init(
    artifact: InlineArtifact, memoID: String, assetID: String, style: Style, opens: Binding<Bool> = .constant(false)
  ) {
    let file = InlineArtifactFile(artifact, memoID: memoID, assetID: assetID)
    self.file = file
    self.style = style
    _opens = opens
    let store = ArtifactStore(loader: InlineAssetLoader())
    if let file { store.seed(file.data, for: file.asset.ref) }
    _store = State(initialValue: store)
  }

  /// Opens the viewer in a window of the screen's own: that window reads the screen's store, which holds no inline content, so
  /// the content is seeded there first. `nil` where the viewer is presented over this screen from the private store.
  private var opener: OpenArtifactAction? {
    guard let file, let openArtifact else { return nil }
    return Self.opener(seeding: file, into: hostStore, then: openArtifact)
  }

  static func opener(
    seeding file: InlineArtifactFile, into store: ArtifactStore?, then open: OpenArtifactAction
  ) -> OpenArtifactAction {
    OpenArtifactAction { request in
      if request.asset.ref == file.asset.ref { store?.seed(file.data, for: file.asset.ref) }
      open(request)
    }
  }

  var body: some View {
    Group {
      if let file {
        switch style {
        case .card:
          ArtifactBlockView(kind: file.asset.kind, source: file.source, asset: file.asset, textRole: .callout)
        case .island(let heading):
          IslandArtifactCard(asset: file.asset, source: file.source, textRole: .callout, heading: heading)
        }
      }
    }
    .onChange(of: opens) { _, wanted in
      guard wanted, let file else { return }
      opens = false
      let request = ArtifactViewerRequest(asset: file.asset, source: file.source)
      if let opener { opener(request) } else { presented = request }
    }
    // Inside the private store: the viewer loads the pin's own ref.
    .modifier(ArtifactViewerPresentation(presented: $presented))
    .environment(\.artifactStore, store)
    .environment(\.openArtifact, opener)
    .onChange(of: file?.asset.ref) { _, ref in
      guard let file, let ref else { return }
      store.seed(file.data, for: ref)
    }
  }
}

/// The bytes and asset record of an inline artifact.
struct InlineArtifactFile {
  let asset: ArtifactAsset
  let data: Data
  /// The artifact as text, shown as code when it cannot be rendered.
  let source: String

  init?(_ artifact: InlineArtifact, memoID: String, assetID: String) {
    let ref = ReplyAssetRef(memoID: memoID, assetID: assetID)
    switch artifact {
    case .document(let format, let title, let content):
      data = Data(content.utf8)
      source = content
      asset = ArtifactAsset(
        ref: ref, kind: .doc, index: 0, title: title, format: format == .html ? .html : .markdown, bytes: data.count)
    case .show(let spec):
      let encoder = IrisJSON.makeEncoder()
      let encoded: Data
      do {
        encoded = try encoder.encode(spec)
      } catch {
        Logger(subsystem: "com.jkrumm.iris", category: "artifact").error(
          "the shown artifact could not be encoded: \(String(describing: error), privacy: .private)")
        return nil
      }
      data = encoded
      guard let text = String(bytes: encoded, encoding: .utf8) else { return nil }
      source = text
      asset = ArtifactAsset(ref: ref, kind: .show, index: 0, title: spec.title, bytes: encoded.count)
    }
  }
}
