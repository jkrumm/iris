import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("ComposerModel")
struct ComposerModelTests {
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func model(
    _ request: ComposerRequest = ComposerRequest(), rig: OutboxRig? = nil, ids: [UInt8] = [1, 2, 3]
  ) -> (ComposerModel, OutboxRig) {
    var remaining = ids
    let rig = rig ?? OutboxRig(client: client)
    let composer = ComposerModel(
      request: request, outbox: rig.service, now: { MemoFactory.now },
      makeID: {
        MemoID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, remaining.isEmpty ? 99 : remaining.removeFirst()))
      })
    return (composer, rig)
  }

  private let firstID = "00000000-0000-0000-0000-000000000001"

  @Test("an empty or blank text cannot be sent")
  func blank() async {
    let (composer, _) = model()
    #expect(!composer.canSend)
    composer.text = " \n  "
    #expect(!composer.canSend)
    #expect(await composer.send() == nil)
    #expect(await client.calls.isEmpty)
  }

  @Test("the text is sent trimmed with the chosen mode, and the memo comes back typed")
  func sends() async throws {
    let (composer, _) = model()
    composer.text = "  Which Postgres index fits? \n"
    guard case .sent(let memo)? = await composer.send(mode: .transcribe) else {
      Issue.record("expected the memo")
      return
    }

    #expect(memo.isTyped && memo.mode == .transcribe && memo.transcript == "Which Postgres index fits?")
    #expect(
      await client.calls == [
        .createTextMemo(
          CreateTextMemoRequest(
            id: firstID, mode: .transcribe, startedAt: MemoFactory.now, text: "Which Postgres index fits?"))
      ])
  }

  @Test(
    "a refusal the server will repeat keeps the composer open with the text and the reason, and sends nothing twice")
  func stalledKeepsTheText() async throws {
    // An unknown thread is a 404: waiting does not help.
    let (composer, rig) = model(ComposerRequest(threadId: "gone"))
    composer.text = "do not lose me"

    #expect(await composer.send() == nil, "the sheet stays open")
    #expect(composer.text == "do not lose me")
    #expect(
      composer.failure?.contains("thread gone not found") == true,
      "and says why: \(String(describing: composer.failure))")
    #expect(await rig.service.queuedItems().isEmpty, "nothing is left in the queue to go out a second time")
  }

  @Test("the typed text is kept until it is sent or queued; a refused one stays")
  func keepsTheDraft() async {
    let drafts = DraftStore()
    let rig = OutboxRig(client: client)
    func composer(_ request: ComposerRequest = ComposerRequest()) -> ComposerModel {
      ComposerModel(request: request, outbox: rig.service, drafts: drafts, serverKey: "a")
    }
    composer().text = "Order a router"
    let reopened = composer()
    #expect(reopened.text == "Order a router" && reopened.openedOnDraft)
    guard case .sent? = await reopened.send() else {
      Issue.record("expected the memo")
      return
    }
    #expect(composer().text.isEmpty)

    composer().text = "for later"
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    #expect(await composer().send() == .queued)
    #expect(composer().text.isEmpty)

    let reply = ComposerRequest(threadId: "gone")
    composer(reply).text = "do not lose me"
    #expect(await composer(reply).send() == nil)
    #expect(composer(reply).text == "do not lose me")
  }

  @Test("the counter counts Unicode code points like the server and blocks past the limit")
  func limit() {
    let (composer, _) = model()
    composer.text = String(repeating: "a", count: CreateTextMemoRequest.maxTextCharacters)
    #expect(composer.canSend && !composer.isOverLimit)
    composer.text += "a"
    #expect(composer.isOverLimit && !composer.canSend)
    composer.text = "👨‍👩‍👧"
    #expect(composer.characterCount == 5)
  }

  @Test("a send the server cannot take is queued, and the retry sends the same memo id")
  func offlineQueuesAndRetriesWithTheSameID() async throws {
    let (composer, rig) = model()
    composer.text = "Router bestellen"
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    #expect(await composer.send() == .queued)
    #expect(await rig.service.queuedItems().map(\.title) == ["Router bestellen"])
    #expect(await rig.service.queuedItems().map(\.kind) == [.typedMemo])

    await rig.clock.advance(by: 2)
    #expect(await rig.drain())
    let ids = await client.calls.compactMap { call -> String? in
      if case .createTextMemo(let request) = call { request.id } else { nil }
    }
    #expect(ids == [firstID, firstID])
    #expect(await client.memos[firstID]?.memo.transcript == "Router bestellen")
  }

  @Test("a Hermes memo opens its conversation, queued included; a text that is only saved opens none")
  func opensTheConversation() async throws {
    let (composer, _) = model()
    composer.text = "Router bestellen"
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    #expect(await composer.send() == .queued)
    #expect(composer.conversation?.id == firstID)
    #expect(composer.conversation?.transcript == "Router bestellen")
    #expect(composer.conversation?.isOutgoing == true)

    composer.text = "Nur speichern"
    _ = await composer.send(mode: .transcribe)
    #expect(composer.conversation == nil)
  }

  @Test("a reply into a thread continues that thread")
  func replyContinuesTheThread() async throws {
    let request = ComposerRequest.reply(toThread: "thread-1")
    #expect(request.threadId == "thread-1")

    let thread = MemoThread(
      id: "thread-1", kind: "hermes", title: "Q", createdAt: MemoFactory.now, updatedAt: MemoFactory.now)
    await client.seed(ThreadDetail(thread: thread, memos: [], messages: []))
    let (composer, _) = model(request)
    composer.text = "and a second question"
    guard case .sent(let memo)? = await composer.send() else {
      Issue.record("expected the memo")
      return
    }
    #expect(memo.threadId == "thread-1")
  }

  @Test("each send button sends its own mode; Hermes is the default")
  func twoSends() async throws {
    let (composer, _) = model()
    #expect(composer.offersTranscribe)
    composer.text = "first"
    guard case .sent(let hermes)? = await composer.send() else {
      Issue.record("expected the memo")
      return
    }
    #expect(hermes.mode == .hermes)
    composer.text = "second"
    guard case .sent(let transcript)? = await composer.send(mode: .transcribe) else {
      Issue.record("expected the memo")
      return
    }
    #expect(transcript.mode == .transcribe)
  }

  @Test("a reply in a thread offers only the Hermes send and refuses Transcribe")
  func threadReplyIsHermesOnly() async {
    let (composer, _) = model(.reply(toThread: "thread-1"))
    composer.text = "and more"
    #expect(!composer.offersTranscribe)
    #expect(await composer.send(mode: .transcribe) == nil)
    #expect(await client.calls.isEmpty, "nothing reached the server")
  }

  @Test("Cancel is off while a send is on the wire and back once it answers")
  func cancelDuringSend() async {
    let (composer, _) = model()
    composer.text = "Hello"
    #expect(composer.canCancel)
    let gate = await client.hold(.createTextMemo)
    let send = Task { await composer.send() }
    defer { gate.release() }
    guard await waitUntilHeld(gate) else { return }
    #expect(composer.isSending && !composer.canCancel)
    gate.release()
    _ = await send.value
    #expect(!composer.isSending && composer.canCancel)
  }
}
