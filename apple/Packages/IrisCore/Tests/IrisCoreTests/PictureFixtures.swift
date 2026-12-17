import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures drawn for tests: a gradient of the given size, as PNG or JPEG, optionally transparent or tagged with an EXIF orientation.
/// Empty bytes when the drawing itself fails, which the test that needs a picture then reports.
enum PictureFixtures {
  static func data(
    width: Int, height: Int, type: UTType = .png, transparent: Bool = false, orientation: Int? = nil
  ) -> Data {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return Data() }
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: transparent ? 0.5 : 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
    let output = NSMutableData()
    guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
    else { return Data() }
    var properties: [CFString: Any] = [:]
    if let orientation { properties[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    return CGImageDestinationFinalize(destination) ? output as Data : Data()
  }

  /// The pixel size and type identifier of encoded bytes.
  static func describe(_ data: Data) -> (width: Int, height: Int, type: String)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return (image.width, image.height, type as String)
  }
}
