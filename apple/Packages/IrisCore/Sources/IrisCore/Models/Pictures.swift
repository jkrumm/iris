import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture ready to go with a memo: a JPEG of at most `PictureReducer.maxPixel` px on the long side, and a small copy to show.
public struct PreparedPicture: Sendable, Equatable, Identifiable {
  public let id: UUID
  /// What goes up (`POST /v1/uploads`).
  public let jpeg: Data
  public let width: Int
  public let height: Int
  /// A JPEG of at most `PictureReducer.thumbnailPixel` px, for the strip under the field.
  public let thumbnail: Data

  public init(id: UUID = UUID(), jpeg: Data, width: Int, height: Int, thumbnail: Data) {
    self.id = id
    self.jpeg = jpeg
    self.width = width
    self.height = height
    self.thumbnail = thumbnail
  }
}

/// Reduces a picture on the device before it goes up: the orientation is applied, the long side is at most 2048 px, a transparent
/// picture is flattened on white and the result is a JPEG. A picture that is already small is not enlarged. The server keeps at most
/// 1600 px, so 2048 leaves it the detail it needs and keeps an upload from a 48 MP photo small.
public enum PictureReducer {
  public static let maxPixel = 2048
  public static let thumbnailPixel = 240
  static let quality = 0.82

  /// `nil` when the bytes are no image ImageIO can read. Does the decoding and encoding on the calling thread; call it off the main actor.
  public static func prepare(_ data: Data, maxPixel: Int = PictureReducer.maxPixel) -> PreparedPicture? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
      let image = scaled(source, maxPixel: maxPixel), let jpeg = encode(image),
      let small = scaled(source, maxPixel: thumbnailPixel), let thumbnail = encode(small, quality: 0.7)
    else { return nil }
    return PreparedPicture(jpeg: jpeg, width: image.width, height: image.height, thumbnail: thumbnail)
  }

  /// The picture's size in pixels, orientation not applied; `nil` for no image.
  static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }
    return (width, height)
  }

  private static func scaled(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
    guard let size = pixelSize(source) else { return nil }
    // The thumbnail call scales to fit and applies the orientation; a limit above the picture's own size keeps it as it is.
    let limit = min(maxPixel, max(size.width, size.height))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: limit,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return opaque(image)
  }

  /// JPEG has no alpha: a picture with some is drawn on white first.
  private static func opaque(_ image: CGImage) -> CGImage {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return image
    default: break
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return image }
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(rect)
    context.draw(image, in: rect)
    return context.makeImage() ?? image
  }

  private static func encode(_ image: CGImage, quality: Double = PictureReducer.quality) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}
