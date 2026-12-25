import IrisCore
import SwiftUI

/// The pictures a turn of the conversation was sent with.
public struct MemoPictures: Equatable, Sendable {
  public var memoID: String
  public var images: [MemoImage]

  public init(memoID: String, images: [MemoImage]) {
    self.memoID = memoID
    self.images = images
  }

  /// `nil` for a memo without pictures.
  public init?(_ memo: Memo) {
    guard !memo.images.isEmpty else { return nil }
    self.init(memoID: memo.id, images: memo.images)
  }
}

extension ReplyAssetRef {
  static let memoImagePrefix = "image-"

  /// The `index`th picture of a memo (`GET /v1/memos/:id/images/:index`), loaded and kept like a reply's file.
  public static func memoImage(memoID: String, index: Int) -> ReplyAssetRef {
    ReplyAssetRef(memoID: memoID, assetID: "\(memoImagePrefix)\(index)")
  }

  /// The picture index when this names a memo's own picture rather than a file of its reply.
  public var memoImageIndex: Int? {
    guard assetID.hasPrefix(Self.memoImagePrefix) else { return nil }
    return Int(assetID.dropFirst(Self.memoImagePrefix.count))
  }
}

/// A picture, or a grid of pictures, above the text of a user turn. One picture keeps its shape; two or more are squares, two or
/// three to a row up to six. A tap opens one full screen. The bytes come from the `ReplyImageStore` of the environment (the
/// authenticated, disk-cached media path), so the view draws a placeholder until they are there.
public struct MemoPicturesView: View {
  private let pictures: MemoPictures

  @Environment(\.replyImageStore) private var store
  @State private var zoomed: ZoomedPicture?

  private static let singleMaxHeight: CGFloat = 240

  public init(_ pictures: MemoPictures) {
    self.pictures = pictures
  }

  public var body: some View {
    Group {
      if pictures.images.count == 1, let only = pictures.images.first {
        single(only)
      } else {
        grid
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    #if os(iOS)
      .fullScreenCover(item: $zoomed) { zoom in
        ZoomableImageView(image: zoom.image, title: zoom.title, onClose: { zoomed = nil })
      }
    #else
      .sheet(item: $zoomed) { zoom in
        ZoomableImageView(image: zoom.image, title: zoom.title, onClose: { zoomed = nil })
        .frame(minWidth: 480, minHeight: 360)
      }
    #endif
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("thread.turn.pictures")
  }

  private func single(_ image: MemoImage) -> some View {
    let ratio = image.height > 0 ? CGFloat(image.width) / CGFloat(image.height) : 1
    return cell(image, total: 1, fill: false)
      .aspectRatio(ratio, contentMode: .fit)
      .frame(maxHeight: Self.singleMaxHeight)
      .clipShape(.rect(cornerRadius: Theme.Radius.control))
  }

  private var grid: some View {
    let count = pictures.images.count
    let columns = count == 2 || count == 4 ? 2 : 3
    return LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.snug), count: columns),
      spacing: Theme.Spacing.snug
    ) {
      ForEach(pictures.images, id: \.index) { image in
        Color.clear
          .aspectRatio(1, contentMode: .fit)
          .overlay { cell(image, total: count, fill: true) }
          .clipShape(.rect(cornerRadius: Theme.Radius.control))
      }
    }
  }

  private func cell(_ image: MemoImage, total: Int, fill: Bool) -> some View {
    PictureCell(
      ref: .memoImage(memoID: pictures.memoID, index: image.index), position: image.index + 1, total: total, fill: fill,
      onOpen: { cg, title in zoomed = ZoomedPicture(image: cg, title: title) })
  }
}

private struct ZoomedPicture: Identifiable {
  let id = UUID()
  let image: CGImage
  let title: String
}

private struct PictureCell: View {
  let ref: ReplyAssetRef
  let position: Int
  let total: Int
  let fill: Bool
  let onOpen: (CGImage, String) -> Void

  @Environment(\.replyImageStore) private var store

  var body: some View {
    content
      .task(id: ref) { await store?.load(ref) }
      .accessibilityIdentifier("thread.turn.picture")
  }

  private var title: String {
    String(
      localized: "Picture \(position) of \(total)", bundle: #bundle,
      comment: "Alt text of one picture of a turn: its place among the pictures")
  }

  @ViewBuilder private var content: some View {
    switch store?.phase(for: ref) ?? .failed {
    case .loading:
      ZStack {
        Theme.Surface.elevated
        ProgressView()
      }
      .accessibilityLabel(Text(verbatim: title))
    case .loaded(let image):
      Button {
        onOpen(image, title)
      } label: {
        let picture = Image(decorative: image, scale: 1).resizable()
        if fill { picture.scaledToFill() } else { picture.scaledToFit() }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: title))
      .accessibilityAddTraits(.isImage)
    case .failed:
      Button {
        Task { await store?.retry(ref) }
      } label: {
        ZStack {
          Theme.Surface.elevated
          Image(systemName: "photo")
            .foregroundStyle(Theme.Ink.muted)
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Picture not available. Tap to try again.", bundle: #bundle,
          comment: "VoiceOver label of a picture that could not be loaded"))
    }
  }
}
