import Foundation
import IrisCore
import SwiftUI

/// An ask's attachment or a pin's content shown by the artifact views a reply uses: the content is seeded into a private
/// `ArtifactStore` under a ref of its own, so the existing document card, island, viewer and island budget work unchanged.
struct InlineArtifactHost: View {
  /// `.card`: a document is a titled card that opens the viewer, a show spec an island (an ask's attachment).
  /// `.island`: both are rendered in place at their height (a pin).
  enum Style { case card, island }

  private let file: InlineArtifactFile?
  private let style: Style
  @State private var store: ArtifactStore

  init(artifact: InlineArtifact, memoID: String, assetID: String, style: Style) {
    let file = InlineArtifactFile(artifact, memoID: memoID, assetID: assetID)
    self.file = file
    self.style = style
    let store = ArtifactStore(loader: InlineAssetLoader())
    if let file { store.seed(file.data, for: file.asset.ref) }
    _store = State(initialValue: store)
  }

  var body: some View {
    Group {
      if let file {
        switch style {
        case .card:
          ArtifactBlockView(kind: file.asset.kind, source: file.source, asset: file.asset, textRole: .callout)
        case .island:
          IslandArtifactCard(asset: file.asset, source: file.source, textRole: .callout)
        }
      }
    }
    .environment(\.artifactStore, store)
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
      guard let encoded = try? encoder.encode(spec) else { return nil }
      data = encoded
      source = String(decoding: encoded, as: UTF8.self)
      asset = ArtifactAsset(ref: ref, kind: .show, index: 0, title: spec.title, bytes: encoded.count)
    }
  }
}
