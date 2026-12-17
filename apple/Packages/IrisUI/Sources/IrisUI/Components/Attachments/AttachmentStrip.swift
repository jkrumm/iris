import ImageIO
import IrisCore
import SwiftUI

/// The pictures of a draft as small thumbnails with a remove button, in one row under the field (or above the bar). A picture still
/// being reduced shows as a spinner tile. Nothing is drawn for an empty draft.
public struct AttachmentStrip: View {
  private let pictures: [PreparedPicture]
  private let preparing: Int
  private let onRemove: (UUID) -> Void

  static let tile: CGFloat = 56

  public init(pictures: [PreparedPicture], preparing: Int = 0, onRemove: @escaping (UUID) -> Void) {
    self.pictures = pictures
    self.preparing = preparing
    self.onRemove = onRemove
  }

  public var body: some View {
    if !pictures.isEmpty || preparing > 0 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Theme.Spacing.snug) {
          ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
            PictureTile(picture: picture, index: index, total: pictures.count, onRemove: { onRemove(picture.id) })
          }
          ForEach(0..<preparing, id: \.self) { _ in
            ProgressView()
              .frame(width: Self.tile, height: Self.tile)
              .background(Theme.Surface.elevated, in: .rect(cornerRadius: Theme.Radius.control))
          }
        }
        .padding(.vertical, Theme.Spacing.tick)
      }
      .scrollClipDisabled()
      .accessibilityElement(children: .contain)
      .accessibilityLabel(
        Text("Attached pictures", bundle: #bundle, comment: "VoiceOver label of the row of pictures under a field")
      )
      .accessibilityIdentifier("attachments.strip")
    }
  }
}

/// One thumbnail: the picture cropped to a square, its alt text for VoiceOver ("Picture 1 of 3"), and a remove button.
private struct PictureTile: View {
  let picture: PreparedPicture
  let index: Int
  let total: Int
  let onRemove: () -> Void

  @State private var image: CGImage?

  var body: some View {
    ZStack(alignment: .topTrailing) {
      thumbnail
        .frame(width: AttachmentStrip.tile, height: AttachmentStrip.tile)
        .clipShape(.rect(cornerRadius: Theme.Radius.control))
        .accessibilityElement()
        .accessibilityLabel(
          Text(
            "Picture \(index + 1) of \(total)", bundle: #bundle,
            comment: "VoiceOver label of one picture: its place among the pictures")
        )
        .accessibilityAddTraits(.isImage)
      Button(action: onRemove) {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 20))
          .symbolRenderingMode(.palette)
          .foregroundStyle(Theme.Ink.primary, Theme.Surface.elevated)
          .padding(Theme.Spacing.hair)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Remove picture", bundle: #bundle,
          comment: "VoiceOver label of the button that removes a picture from a draft")
      )
      .accessibilityIdentifier("attachments.remove")
    }
    .task(id: picture.id) { image = Self.decode(picture.thumbnail) }
  }

  @ViewBuilder private var thumbnail: some View {
    if let image {
      Image(decorative: image, scale: 1)
        .resizable()
        .scaledToFill()
    } else {
      Theme.Surface.elevated
    }
  }

  private static func decode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }
}
