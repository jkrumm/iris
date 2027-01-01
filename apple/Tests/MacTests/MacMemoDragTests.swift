import CoreTransferable
import IrisCore
import Testing
import UniformTypeIdentifiers

@testable import IrisMac

@MainActor
@Suite("Mac chat drag")
struct MacMemoDragTests {
  private static let finished = "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34"

  @Test("another app gets the headline and the reply, never the id")
  func textForm() async throws {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), takeEngine: FakeTakeEngine(), permission: FakeMicrophonePermission(),
      hotkey: FakeTakeHotkey())
    // Seeded here, not by `begin()`: its follow task would seed only after the load below had asked.
    await SampleData.seed(try #require(root.fakeAPI))
    let model = root.detailModel(for: Self.finished)
    await model.load()
    let memo = try #require(model.memo(id: Self.finished))
    let reply = try #require(memo.plainReply)

    let exported = try await MacMemoDrag(memo).exported(as: .utf8PlainText)
    let text = try #require(String(data: exported, encoding: .utf8))
    #expect(text == "\(memo.listHeadline)\n\n\(reply)")
    #expect(!text.contains(memo.rowID))
  }
}
