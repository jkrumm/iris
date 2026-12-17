#if os(iOS)
  import CoreGraphics
  import Foundation
  import ImageIO
  import IrisCore
  import SnapshotTesting
  import SwiftUI
  import Testing
  import UniformTypeIdentifiers

  @testable import IrisUI

  /// The pictures of a turn (one, three, six) in the iPhone's and the Mac's conversation, the strip of a draft, light and dark.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct PictureSnapshotTests {
    private static let colors: [(CGFloat, CGFloat, CGFloat)] = [
      (0.25, 0.45, 0.85), (0.85, 0.45, 0.25), (0.3, 0.7, 0.4), (0.7, 0.35, 0.7), (0.9, 0.75, 0.2), (0.35, 0.65, 0.75),
    ]

    /// A flat picture with a lighter band, so a crop and an aspect ratio show.
    private static func image(_ index: Int, width: Int = 480, height: Int = 320) -> CGImage? {
      let (red, green, blue) = colors[index % colors.count]
      guard
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
      context.fill(CGRect(x: 0, y: height / 3, width: width, height: height / 6))
      return context.makeImage()
    }

    private static func png(_ index: Int) -> Data {
      let output = NSMutableData()
      guard let image = image(index),
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
      else { return Data() }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? output as Data : Data()
    }

    private struct Never: ReplyAssetLoader {
      func data(for ref: ReplyAssetRef) async throws -> Data { throw CancellationError() }
    }

    private static func store(count: Int) -> ReplyImageStore {
      let store = ReplyImageStore(loader: Never())
      for index in 0..<count {
        if let picture = image(index) { store.seed(picture, for: .memoImage(memoID: "m", index: index)) }
      }
      return store
    }

    private static func turn(_ count: Int, style: ConversationTurnList.Style) -> some View {
      let images = (0..<count).map { MemoImage(index: $0, width: 480, height: 320) }
      let turn = ConversationTurn(
        id: "m.user", memoID: "m", date: nil, content: .user("Which of these is the right one?"),
        pictures: MemoPictures(memoID: "m", images: images))
      return VStack(alignment: .leading, spacing: style.rowSpacing) {
        ConversationTurnList(turns: [turn], style: style, dayTitle: { _ in "Today" })
      }
      .padding(Theme.Spacing.lg)
      .environment(\.replyImageStore, store(count: count))
      .environment(\.locale, Locale(identifier: "en"))
    }

    private static func assertBothStyles(_ count: Int, testName: String = #function) {
      SnapshotSupport.assertFitting(turn(count, style: .phone), width: 390, variant: "phone", testName: testName)
      SnapshotSupport.assertFitting(turn(count, style: .mac), width: 560, variant: "mac", testName: testName)
    }

    @Test("a turn with one picture keeps the picture's shape", .tags(.snapshot))
    func onePicture() {
      Self.assertBothStyles(1)
    }

    @Test("a turn with three pictures is a row of squares", .tags(.snapshot))
    func threePictures() {
      Self.assertBothStyles(3)
    }

    @Test("a turn with six pictures is a grid of two rows", .tags(.snapshot))
    func sixPictures() {
      Self.assertBothStyles(6)
    }

    @Test("the draft's strip with three pictures and one still being reduced", .tags(.snapshot))
    func strip() {
      let pictures = (0..<3).compactMap { index in PictureReducer.prepare(Self.png(index)) }
      let view = AttachmentStrip(pictures: pictures, preparing: 1, onRemove: { _ in })
        .padding(Theme.Spacing.lg)
        .environment(\.locale, Locale(identifier: "en"))
      SnapshotSupport.assertFitting(view, width: 390)
    }
  }
#endif
