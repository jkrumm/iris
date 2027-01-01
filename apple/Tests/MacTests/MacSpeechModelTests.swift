import Foundation
import Testing

@testable import IrisMac

@MainActor
@Suite("Speech model in Settings")
struct MacSpeechModelTests {
  private let german = Locale(identifier: "de_DE")

  private func model(_ fake: FakeSpeechModelStatus) async -> MacSpeechModel {
    let model = MacSpeechModel(status: fake, locale: german)
    await model.refresh()
    return model
  }

  private func waiting(_ fake: FakeSpeechModelStatus) async {
    #expect(await eventually { await fake.isWaiting })
  }

  @Test("each state gives its text and button")
  func states() async {
    let missing = await model(FakeSpeechModelStatus(.missing))
    #expect(missing.buttonTitle == "Download \(missing.languageName)")
    #expect(missing.note == "Apple's speech model. It stays on this Mac.")
    let busy = await model(FakeSpeechModelStatus(.downloading(nil)))
    #expect(busy.buttonTitle == nil && busy.readyText == nil && busy.isFollowing)
    let installed = await model(FakeSpeechModelStatus(.installed))
    #expect(installed.buttonTitle == nil && installed.readyText == "Ready" && installed.note == nil)
    let unsupported = await model(FakeSpeechModelStatus(.unsupported))
    #expect(unsupported.buttonTitle == nil && unsupported.readyText == nil)
    #expect(unsupported.note?.contains(unsupported.languageName) == true)
  }

  @Test("reading the state downloads nothing")
  func nothingWithoutAPress() async {
    let fake = FakeSpeechModelStatus(.missing)
    let model = await model(fake)
    await model.refresh()
    #expect(await fake.downloads == 0)
  }

  @Test("two presses start one download")
  func oneDownload() async {
    let fake = FakeSpeechModelStatus(.missing)
    let model = await model(fake)
    model.startDownload()
    model.startDownload()
    await waiting(fake)
    await model.refresh()
    #expect(model.state == .downloading(0))
    await fake.finish()
    await model.settled()
    #expect(await fake.downloads == 1)
    #expect(model.state == .installed)
  }

  @Test("a failed download gives its reason and can be repeated")
  func retry() async {
    let fake = FakeSpeechModelStatus(.missing)
    let model = await model(fake)
    model.startDownload()
    await waiting(fake)
    await fake.finish(failure: "offline")
    await model.settled()
    await model.refresh()
    #expect(model.state == .failed("offline"))
    #expect(model.buttonTitle == "Retry" && model.note == "offline")
    model.startDownload()
    await waiting(fake)
    await fake.finish()
    await model.settled()
    #expect(await fake.downloads == 2)
    #expect(model.state == .installed)
  }

  @Test("after the download the preview is available without a restart")
  func previewAvailable() async {
    let fake = FakeSpeechModelStatus(.missing)
    let engine = SpeechAnalyzerPreviewEngine(model: fake)
    let model = await model(fake)
    #expect(await !engine.isAvailable(for: german))
    model.startDownload()
    await waiting(fake)
    await fake.finish()
    await model.settled()
    #expect(await engine.isAvailable(for: german))
  }
}
