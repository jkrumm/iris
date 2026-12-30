import AppKit
import Foundation
import IrisCore
import SwiftUI
import Testing
import UserNotifications

@testable import IrisMac

/// The Agents view's keys, the open-question dot and the ask banners with their actions (plan row ia-mac-agents).
@MainActor
@Suite("Mac agents")
struct MacAgentsTests {
  private func fake(_ asks: Ask...) async -> FakeAPIClient {
    let fake = FakeAPIClient(deviceID: "mac", now: { AskSamples.now })
    for ask in asks { await fake.seed(ask) }
    return fake
  }

  private func fakeRoot(poster: RecordingAskNotificationPoster = RecordingAskNotificationPoster()) -> MacCompositionRoot
  {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), askPoster: poster)
  }

  // MARK: Loading

  private func listRequests(_ root: MacCompositionRoot) async -> Int {
    await root.fakeAPI?.calls.filter {
      switch $0 {
      case .asks, .pins: true
      default: false
      }
    }.count ?? 0
  }

  private var pinEvent: ServerEvent { .pinUpdated(PinEvent(key: "usage")) }

  @Test("a pin event sends no request without the Agents view; with it, or after a failed load, it does")
  func pinEvents() async {
    let root = fakeRoot()
    await root.followAgents(pinEvent)?.value
    root.scope = .agents
    await root.followAgents(pinEvent)?.value
    root.scope = .chats
    root.windowDidAppear()
    await root.followAgents(pinEvent)?.value
    #expect(await listRequests(root) == 0)

    root.scope = .agents
    await root.followAgents(pinEvent)?.value
    #expect(await listRequests(root) == 2)

    root.windowDidDisappear()
    await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .listAsks)
    await root.loadAgents()
    let failed = await listRequests(root)
    await root.followAgents(pinEvent)?.value
    #expect(await listRequests(root) == failed + 2)
  }

  @Test("the Agents view loads when it appears", .timeLimit(.minutes(1)))
  func viewLoadsOnAppear() async throws {
    let root = fakeRoot()
    let window = NSWindow(contentViewController: NSHostingController(rootView: MacAgentsView(root: root)))
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    defer { window.close() }
    while await listRequests(root) < 2 { try await Task.sleep(for: .milliseconds(20)) }
  }

  // MARK: Keys

  @Test("a digit chooses the option at that position on the card")
  func digitChooses() async throws {
    let api = await fake(AskSamples.twoOptions)
    let card = AskCardModel(ask: AskSamples.twoOptions, api: api)
    #expect(await MacAskKeys.press("2", on: card))
    #expect(try await api.ask(id: "ask-two").answer?.option == "wait")
    #expect(card.phase == .answered)
  }

  @Test("1 to 5 are bound, nothing else is: a position past the options, 0, 6 and letters go on to others")
  func boundKeys() async {
    let api = await fake(AskSamples.fiveOptions)
    let card = AskCardModel(ask: AskSamples.fiveOptions, api: api)
    for key in ["1", "2", "3", "4", "5"] { #expect(MacAskKeys.isBound(Character(key), on: card)) }
    for key in ["0", "6", "a", " "] { #expect(!MacAskKeys.isBound(Character(key), on: card)) }
    let two = AskCardModel(ask: AskSamples.twoOptions, api: api)
    #expect(MacAskKeys.isBound("2", on: two) && !MacAskKeys.isBound("3", on: two))
    #expect(Ask.keyedOptionLimit == 5)
  }

  @Test("a destructive option asks again: the first press confirms, the second sends")
  func destructiveConfirms() async throws {
    let api = await fake(AskSamples.destructive)
    let card = AskCardModel(ask: AskSamples.destructive, api: api)
    #expect(await MacAskKeys.press("2", on: card))
    #expect(card.phase == .confirming(option: "discard"))
    #expect(try await api.ask(id: "ask-destructive").state == .open)
    #expect(await MacAskKeys.press("2", on: card))
    #expect(try await api.ask(id: "ask-destructive").answer?.option == "discard")
  }

  @Test("an ask that no longer takes an answer ignores the keys")
  func answeredIgnoresKeys() async throws {
    let api = await fake(AskSamples.twoOptions)
    let card = AskCardModel(ask: AskSamples.twoOptions, api: api)
    #expect(await MacAskKeys.press("1", on: card))
    #expect(!(await MacAskKeys.press("2", on: card)))
    #expect(try await api.ask(id: "ask-two").answer?.option == "deploy")
  }

  // MARK: The dot

  @Test("the menu-bar dot shows while a question is open and goes when it is answered")
  func dot() async throws {
    let root = fakeRoot()
    #expect(!root.hasOpenAsk)
    await root.fakeAPI?.seed(AskSamples.twoOptions)
    await root.loadAgents()
    #expect(root.hasOpenAsk && root.agents.openCount == 1)
    _ = try await root.fakeAPI?.answerAsk(id: "ask-two", request: AnswerAskRequest(option: "wait"))
    await root.loadAgents()
    #expect(!root.hasOpenAsk && root.agents.openCount == 0)
  }

  @Test("the Agents scope leaves the list's filters alone, and opening a memo leaves the Agents view")
  func scope() async {
    let root = fakeRoot()
    root.scope = .favorites
    let favorites = root.windowHistory.filters
    root.scope = .agents
    #expect(root.windowHistory.filters == favorites)
    root.showAgents()
    #expect(root.scope == .agents)
    root.show("0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34")
    #expect(root.scope == .chats && root.selectedMemoID != nil)
    root.showAgents()
    root.newMemo()
    #expect(root.scope == .chats && root.selectedMemoID == nil)
  }

  // MARK: Banners

  @Test("the first list is the baseline; a question that opens later gets a banner, the options as buttons")
  func announcesNewQuestion() async {
    let poster = RecordingAskNotificationPoster()
    let notifier = MacAskNotifier(poster: poster, connectionID: "c1")
    await notifier.reconcile(open: [AskSamples.noOptions])
    #expect(await poster.posted.isEmpty)
    await notifier.reconcile(open: [AskSamples.noOptions, AskSamples.twoOptions])
    await notifier.reconcile(open: [AskSamples.noOptions, AskSamples.twoOptions])
    let posted = await poster.posted
    #expect(posted.map(\.askID) == ["ask-two"])
    #expect(posted.first?.title == "builder" && posted.first?.body == "Deploy build 1742 to production?")
    #expect(posted.first?.connectionID == "c1")
    // The recommended option first, then the other, then the text input; no voice entry on the Mac.
    #expect(posted.first?.buttons.map(\.identifier) == ["ASK.option.deploy", "ASK.option.wait", "ASK.reply"])
  }

  @Test("at most four option buttons; a question that takes no text has no input; a destructive option is marked")
  func buttons() {
    let five = MacAskNotification(ask: AskSamples.fiveOptions, connectionID: "c1")
    #expect(five.buttons.count == 5)
    #expect(five.buttons.last?.identifier == "ASK.reply")
    #expect(five.buttons.dropLast().allSatisfy { if case .option = $0.kind { true } else { false } })
    let destructive = MacAskNotification(ask: AskSamples.destructive, connectionID: "c1")
    #expect(destructive.buttons.map(\.identifier) == ["ASK.option.deploy", "ASK.option.discard"])
    #expect(destructive.buttons.last?.kind == .option(id: "discard", label: "Discard the build", destructive: true))
    #expect(
      MacAskNotification(ask: AskSamples.noOptions, connectionID: "c1").buttons.map(\.identifier) == ["ASK.reply"])
  }

  @Test("an ask that is no longer open loses its banner; a denied permission posts nothing and does not retry")
  func withdrawsAndRespectsPermission() async {
    let poster = RecordingAskNotificationPoster()
    let notifier = MacAskNotifier(poster: poster, connectionID: "c1")
    await notifier.reconcile(open: [])
    await notifier.reconcile(open: [AskSamples.twoOptions])
    #expect(await poster.delivered.map(\.askID) == ["ask-two"])
    await notifier.reconcile(open: [])
    #expect(await poster.delivered.isEmpty)

    let denied = RecordingAskNotificationPoster(permission: .denied)
    let quiet = MacAskNotifier(poster: denied, connectionID: "c1")
    await quiet.reconcile(open: [])
    await quiet.reconcile(open: [AskSamples.twoOptions])
    await denied.setPermission(.allowed)
    await quiet.reconcile(open: [AskSamples.twoOptions])
    #expect(await denied.posted.isEmpty)
  }

  @Test("the first list takes back the banner of an ask that closed while the app was off")
  func firstListWithdrawsClosedAsks() async throws {
    let poster = RecordingAskNotificationPoster()
    // Banners an earlier run left in Notification Center.
    try await poster.post(MacAskNotification(ask: AskSamples.twoOptions, connectionID: "c1"))
    try await poster.post(MacAskNotification(ask: AskSamples.noOptions, connectionID: "c1"))
    let notifier = MacAskNotifier(poster: poster, connectionID: "c1")
    await notifier.reconcile(open: [AskSamples.noOptions])
    #expect(await poster.delivered.map(\.askID) == ["ask-none"])
    #expect(await poster.posted.count == 2, "the first list announces nothing")
  }

  @Test("a banner that failed to post is tried again with the next list")
  func retriesAFailedPost() async {
    let poster = RecordingAskNotificationPoster()
    let notifier = MacAskNotifier(poster: poster, connectionID: "c1")
    await notifier.reconcile(open: [])
    await poster.failNextPosts(1)
    await notifier.reconcile(open: [AskSamples.twoOptions])
    #expect(await poster.posted.isEmpty)
    await notifier.reconcile(open: [AskSamples.twoOptions])
    #expect(await poster.posted.map(\.askID) == ["ask-two"])
  }

  @Test("another server starts a new baseline")
  func resetStartsOver() async {
    let poster = RecordingAskNotificationPoster()
    let notifier = MacAskNotifier(poster: poster, connectionID: "c1")
    await notifier.reconcile(open: [])
    notifier.reset(connectionID: "c2")
    await notifier.reconcile(open: [AskSamples.twoOptions])
    #expect(await poster.posted.isEmpty)
    #expect(notifier.connectionID == "c2")
  }

  // MARK: Actions

  @Test("a click on the banner opens the ask; a button answers with its option; typed text answers with the text")
  func decodesActions() {
    #expect(MacAskResponse.decode(actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil) == .open)
    #expect(
      MacAskResponse.decode(actionIdentifier: "ASK.option.deploy", userText: nil)
        == .answer(AskChoice(option: "deploy")))
    #expect(
      MacAskResponse.decode(actionIdentifier: AskNotification.replyAction, userText: "  tomorrow \n")
        == .answer(AskChoice(text: "tomorrow")))
    #expect(MacAskResponse.decode(actionIdentifier: AskNotification.replyAction, userText: "  ") == nil)
    #expect(MacAskResponse.decode(actionIdentifier: UNNotificationDismissActionIdentifier, userText: nil) == nil)
    #expect(MacAskResponse.decode(actionIdentifier: "ASK.voice", userText: nil) == nil)
  }

  private final class Notices {
    var posted: [MacAskNotice] = []
  }

  private func answerer(_ api: FakeAPIClient, store: InMemoryPendingAskAnswerStore, notices: Notices) -> MacAskAnswerer
  {
    MacAskAnswerer(client: { api }, store: store, notify: { notice, _ in notices.posted.append(notice) })
  }

  @Test("an option from a banner is posted and settles the store; typed text is posted as the answer")
  func answerPosts() async throws {
    let api = await fake(AskSamples.twoOptions, AskSamples.noOptions)
    let store = InMemoryPendingAskAnswerStore()
    let notices = Notices()
    let answerer = answerer(api, store: store, notices: notices)
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy")) == .sent)
    #expect(try await api.ask(id: "ask-two").answer?.option == "deploy")
    #expect(await answerer.answer(askID: "ask-none", choice: AskChoice(text: "tomorrow")) == .sent)
    #expect(try await api.ask(id: "ask-none").answer?.text == "tomorrow")
    #expect(await store.all().isEmpty && notices.posted.isEmpty)
  }

  @Test(
    "a lost connection or a foreign server keeps the answer and says so; the next flush sends it",
    arguments: [APIError.transport(.notConnectedToInternet), .unexpectedStatus(404)])
  func answerKept(failure: APIError) async throws {
    let api = await fake(AskSamples.twoOptions)
    let store = InMemoryPendingAskAnswerStore()
    let notices = Notices()
    await api.enqueueFailure(failure, for: .answerAsk)
    #expect(
      await answerer(api, store: store, notices: notices).answer(askID: "ask-two", choice: AskChoice(option: "deploy"))
        == .kept)
    #expect(await store.all().map(\.askID) == ["ask-two"])
    #expect(notices.posted == [.notSent])
    _ = await AskAnswerDelivery.flush(api: api, store: store)
    #expect(await store.all().isEmpty)
    #expect(try await api.ask(id: "ask-two").answer?.option == "deploy")
  }

  @Test("an answer that is neither sent nor saved says so; one that is only not saved is sent")
  func answerUnsaved() async throws {
    let api = await fake(AskSamples.twoOptions)
    let store = InMemoryPendingAskAnswerStore(saveError: CocoaError(.fileWriteOutOfSpace))
    let notices = Notices()
    let answerer = answerer(api, store: store, notices: notices)
    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy")) == .notSaved)
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy")) == .sent)
    #expect(notices.posted == [.notSaved])
  }

  @Test("an ask answered first, or an answer the server refuses, is dropped with a notice")
  func answerClosedOrRefused() async throws {
    let api = await fake(AskSamples.twoOptions)
    let store = InMemoryPendingAskAnswerStore()
    let notices = Notices()
    let answerer = answerer(api, store: store, notices: notices)
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "nope")) == .refused)
    _ = try await api.answerAsk(id: "ask-two", request: AnswerAskRequest(option: "wait"))
    #expect(await answerer.answer(askID: "ask-two", choice: AskChoice(option: "deploy")) == .alreadyAnswered)
    #expect(try await api.ask(id: "ask-two").answer?.option == "wait")
    #expect(await store.all().isEmpty)
    #expect(notices.posted == [.notAccepted, .alreadyAnswered])
  }

  @Test(
    "a button of a banner answers through the root; the dot and the banner go; a banner of another server is ignored")
  func rootAnswersFromBanner() async throws {
    let poster = RecordingAskNotificationPoster()
    let root = fakeRoot(poster: poster)
    await root.loadAgents()
    await root.fakeAPI?.seed(AskSamples.twoOptions)
    await root.loadAgents()
    #expect(await poster.delivered.map(\.askID) == ["ask-two"] && root.hasOpenAsk)

    root.answerFromNotification(askID: "ask-two", connection: "another", response: .answer(AskChoice(option: "deploy")))
    #expect(root.hasOpenAsk)

    root.answerFromNotification(
      askID: "ask-two", connection: root.notifier.connectionID, response: .answer(AskChoice(option: "wait")))
    #expect(await eventually { !root.hasOpenAsk })
    #expect(try await root.fakeAPI?.ask(id: "ask-two").answer?.option == "wait")
    #expect(await eventually { await poster.delivered.isEmpty })
  }

  @Test("a banner answer from a Mac that never registered registers it and is sent once more")
  func rootRegistersBeforeAnswering() async throws {
    let root = fakeRoot()
    await root.loadAgents()
    await root.fakeAPI?.seed(AskSamples.twoOptions)
    await root.loadAgents()
    await root.fakeAPI?.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    root.answerFromNotification(
      askID: "ask-two", connection: root.notifier.connectionID, response: .answer(AskChoice(option: "deploy")))
    #expect(await eventually { !root.hasOpenAsk })
    let registers = await root.fakeAPI?.calls.filter { if case .registerDevice = $0 { true } else { false } }.count
    #expect(registers == 1)
    #expect(try await root.fakeAPI?.ask(id: "ask-two").answer?.option == "deploy")
  }

  @Test("a click on the banner opens the Agents view on that ask")
  func rootOpensFromBanner() {
    let root = fakeRoot()
    root.answerFromNotification(askID: "ask-two", connection: root.notifier.connectionID, response: .open)
    #expect(root.scope == .agents && root.agentsFocusID == "ask-two" && root.agentsFocusRequest == 1)
    #expect(root.takeAgentsFocus() == "ask-two")
    #expect(root.takeAgentsFocus() == nil)
  }
}
