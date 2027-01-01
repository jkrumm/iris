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

  /// The share extension's sheet with one picture, with six, a link, text and a PDF, a refused PDF, a failed send and no saved connection, light and dark.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct ShareSheetSnapshotTests {
    private static let colors: [(CGFloat, CGFloat, CGFloat)] = [
      (0.25, 0.45, 0.85), (0.85, 0.45, 0.25), (0.3, 0.7, 0.4), (0.7, 0.35, 0.7), (0.9, 0.75, 0.2), (0.35, 0.65, 0.75),
    ]

    private static func png(_ index: Int) -> Data {
      let (red, green, blue) = colors[index % colors.count]
      let output = NSMutableData()
      guard
        let context = CGContext(
          data: nil, width: 390, height: 844, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
      else { return Data() }
      context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 390, height: 844))
      context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
      context.fill(CGRect(x: 0, y: 300, width: 390, height: 140))
      guard let image = context.makeImage() else { return Data() }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? output as Data : Data()
    }

    /// A sheet on a fake server with two presets, so the model chip shows; `failure` scripts the failed state.
    private static func model(
      pictures: Int, link: String? = nil, text: String = "", connected: Bool = true, failing: Bool = false
    ) async -> ShareModel {
      let fake = FakeAPIClient()
      await fake.setPresets([
        ModelPreset(id: "fast", label: "Fast", detail: "Quick answers", isDefault: true),
        ModelPreset(id: "deep", label: "Deep", detail: "Slower, more thorough"),
      ])
      let presets = PresetStore(client: fake)
      await presets.refresh()
      let model = ShareModel(client: connected ? fake : nil, presets: presets)
      for index in 0..<pictures { await model.add(.image(png(index))) }
      if let link, let url = URL(string: link) { await model.add(.link(url)) }
      model.text = text
      if failing {
        await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
        await model.send()
      }
      return model
    }

    private static func sheet(_ model: ShareModel) -> some View {
      ShareSheetView(model: model, onCancel: {}, onFinished: {})
        .environment(\.locale, Locale(identifier: "en"))
    }

    @Test("one picture with words and the model chip", .tags(.snapshot))
    func onePicture() async {
      let model = await Self.model(pictures: 1, text: "Which of these error messages matters?")
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("six pictures fill the row", .tags(.snapshot))
    func sixPictures() async {
      let model = await Self.model(pictures: 6)
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("a web link with words", .tags(.snapshot))
    func link() async {
      let model = await Self.model(pictures: 0, link: "https://example.com/reports/weekly", text: "Summarize this")
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("shared text and a PDF, each in its own row", .tags(.snapshot))
    func textAndFile() async {
      let model = await Self.model(pictures: 0, text: "What is open here?")
      let pages = Array(repeating: "A page of the report.", count: 3)
      await model.add(.pdf(.success(SharedDocument(name: "quarterly report.pdf", pages: pages, pageCount: 3))))
      await model.add(.text("The marked paragraph, as it was in the other app, long enough to take a second line."))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("a long PDF says which pages are sent", .tags(.snapshot))
    func longFile() async {
      let model = await Self.model(pictures: 0)
      let pages = Array(repeating: String(repeating: "Words of a page. ", count: 100), count: 40)
      await model.add(.pdf(.success(SharedDocument(name: "handbook.pdf", pages: pages, pageCount: 40))))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("a scan is refused in a sentence", .tags(.snapshot))
    func scan() async {
      let model = await Self.model(pictures: 0)
      await model.add(.pdf(.failure(.scan)))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("a locked PDF is refused in a sentence", .tags(.snapshot))
    func locked() async {
      let model = await Self.model(pictures: 0)
      await model.add(.pdf(.failure(.locked)))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("a failed send keeps the sheet and offers Try again", .tags(.snapshot))
    func failed() async {
      let model = await Self.model(pictures: 2, text: "Please look at these", failing: true)
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    private static func recording() -> SharedAudio {
      SharedAudio(
        name: "voice message.m4a", url: URL(filePath: "/nowhere/voice message.m4a"), seconds: 754, digest: "sample")
    }

    @Test(
      "a recording with its name and length, Transcribe chosen", .tags(.snapshot),
      .disabled("reference pictures not recorded yet"))
    func audio() async {
      let model = await Self.model(pictures: 0)
      await model.add(.audio(.success(Self.recording())))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test(
      "a recording to ask Iris about, with the model chip", .tags(.snapshot),
      .disabled("reference pictures not recorded yet"))
    func audioAsk() async {
      let model = await Self.model(pictures: 0)
      await model.add(.audio(.success(Self.recording())))
      model.audioMode = .hermes
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test(
      "a recording that cannot be read is refused by name", .tags(.snapshot),
      .disabled("reference pictures not recorded yet"))
    func audioRefused() async {
      let model = await Self.model(pictures: 0)
      await model.add(.audio(.failure(SharedAudio.Refusal(name: "voice message.opus", reason: .unreadable))))
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }

    @Test("no saved connection says so", .tags(.snapshot))
    func notConnected() async {
      let model = await Self.model(pictures: 1, connected: false)
      SnapshotSupport.assertLightAndDark(Self.sheet(model), width: 390, height: 560)
    }
  }
#endif
