import IrisCore
import IrisUI

extension ArtifactItem {
  /// The symbol a list row shows for the artifact's kind and format.
  var symbolName: String {
    switch (kind, format) {
    case (.show, _): "chart.bar"
    case (.doc, .html): "chevron.left.forwardslash.chevron.right"
    case (.doc, _): "doc.richtext"
    }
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
