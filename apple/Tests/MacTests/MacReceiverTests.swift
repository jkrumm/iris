import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac reply receiver")
struct MacReceiverTests {
  private let memoID = SampleData.hermesThreadID

  /// A fake root with the window on a conversation, whose newest turn came from the chat 12 when `fromChat`, on a server
  /// that takes `to` when `offersChats`.
  private func open(fromChat: Bool = true, offersChats: Bool = true) async throws
    -> (root: MacCompositionRoot, conversation: MacMemoDetailModel, composer: ComposerModel)
  {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument, "-IrisFakeStepMs", "40"],
      credentials: InMemoryCredentialStore(), poster: RecordingNotificationPoster())
    root.begin()
    #expect(await eventually { !root.windowHistory.memos.isEmpty || !root.history.memos.isEmpty })
    let fake = try #require(root.fakeAPI)
    await fake.setChats(offersChats)
    await root.factory.refreshAddress()
    if fromChat { try await fake.markFromChat(memoID: memoID) }
    root.windowDidAppear()
    root.selectedMemoID = memoID
    let conversation = root.detailModel(for: memoID)
    await conversation.load()
    let thread = try #require(conversation.replyThreadID)
    return (root, conversation, root.composer(for: thread))
  }

  private func sent(_ root: MacCompositionRoot) async -> [CreateTextMemoRequest] {
    await (root.fakeAPI?.calls ?? []).compactMap { call in
      guard case .createTextMemo(let request) = call else { return nil }
      return request
    }
  }

  @Test("a typed reply names the chat, and none once switched to Hermes", .timeLimit(.minutes(1)))
  func typed() async throws {
    let (root, conversation, composer) = try await open()
    #expect(root.replyTarget(for: conversation).chat?.title == "Ship")
    composer.text = "For the chat"
    await root.send(composer, through: conversation)
    root.perform(.switchReceiver)
    #expect(conversation.choseHermes)
    composer.text = "For Hermes"
    await root.send(composer, through: conversation)

    let requests = await sent(root)
    #expect(requests.map(\.text) == ["For the chat", "For Hermes"])
    #expect(requests.map(\.to) == [.chat(12), nil])
    #expect(requests.first?.preset == nil, "a chat runs no model")
  }

  @Test("a spoken reply takes the composer's receiver", .timeLimit(.minutes(1)))
  func spoken() async throws {
    let (root, conversation, _) = try await open()
    let engine = try #require(root.fakeTake)
    root.talk(in: conversation.replyThreadID)
    await root.recording.settled()
    #expect(engine.startedReceivers == [.chat(12)] && root.recording.receiverName == "Ship")
    #expect(!root.recording.offersPreset)
    root.recording.cancel()
    await root.recording.settled()

    conversation.choseHermes = true
    root.talk(in: conversation.replyThreadID)
    await root.recording.settled()
    #expect(engine.startedReceivers == [.chat(12), nil] && root.recording.receiverName == nil)
    root.recording.cancel()
    await root.recording.settled()
  }

  @Test("a voice link's reply takes the conversation's receiver", .timeLimit(.minutes(1)))
  func link() async throws {
    let (root, _, _) = try await open()
    root.router.ready()
    let url = try #require(URL(string: "iris://memo/\(memoID)?focus=voice"))
    root.router.open([url])
    await root.router.voiceReply?.value
    await root.recording.settled()
    #expect(root.fakeTake?.startedReceivers == [.chat(12)] && root.recording.receiverName == "Ship")
    root.recording.cancel()
    await root.recording.settled()
  }

  @Test("no line without the capability or a chat", .timeLimit(.minutes(1)))
  func notOffered() async throws {
    for (fromChat, offersChats) in [(true, false), (false, true)] {
      let (root, conversation, _) = try await open(fromChat: fromChat, offersChats: offersChats)
      let target = root.replyTarget(for: conversation)
      #expect(!target.isOffered && target.to == nil)
      #expect(try !#require(root.commandState.chat).canSwitchReceiver)
    }
  }
}
