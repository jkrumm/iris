import IrisCore
import IrisUI

extension ArtifactItem {
  /// The symbol a list row shows for the artifact's kind and format.
  var symbolName: String {
    ArtifactGlyph.symbolName(show: kind == .show, isHTML: format == .html)
  }
}

extension ArtifactItem {
  /// The record a preview card of the list needs. The list carries no file size and no fence index, and a card shows neither.
  var previewAsset: ArtifactAsset {
    ArtifactAsset(
      ref: ReplyAssetRef(memoID: memoId, assetID: assetId), kind: kind == .show ? .show : .doc, index: 0, title: title,
      format: format.map { $0 == .html ? .html : .markdown }, bytes: 0)
  }
}

/// What the viewer needs for an item of the artifact list: the memo's own record of it (its size and fence index) and the fence
/// as written, shown as code when the file cannot be. Shared by the iPhone's and the Mac's gallery.
enum ArtifactViewerLookup {
  static func request(for item: ArtifactItem, api: any APIClient) async -> ArtifactViewerRequest? {
    guard let memo = try? await api.memo(id: item.memoId).memo,
      let asset = memo.artifactAssets.values.first(where: { $0.ref.assetID == item.assetId })
    else { return nil }
    let source = MessageBlock.split(memo.replyText ?? "").lazy
      .compactMap { block -> String? in
        guard case .artifact(let kind, let index, let source) = block, kind == asset.kind, index == asset.index else {
          return nil
        }
        return source
      }
      .first
    return ArtifactViewerRequest(asset: asset, source: source ?? "")
  }
}
