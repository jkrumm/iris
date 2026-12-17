import Foundation
import IrisCore
import Testing
import UserNotifications

@testable import Iris

@MainActor
@Suite("PushAppDelegate and asks")
struct PushAppDelegateAskTests {
  private func attach(_ delegate: PushAppDelegate) -> ConversationRouter {
    let router = ConversationRouter(log: { _, _ in })
    delegate.attach(router: router, presence: ConversationPresence(), play: { _ in })
    return router
  }

  private func answerer(
    fake: FakeAPIClient, unlocked: Bool = true, store: InMemoryPendingAskAnswerStore = InMemoryPendingAskAnswerStore()
  ) -> AskNotificationAnswerer {
    AskNotificationAnswerer(
      client: { () -> (any APIClient)? in fake }, store: store, isUnlocked: { unlocked }, notify: { _, _ in })
  }

  @Test("a cold start: a tap on an ask waits for the root and then opens the ask")
  func coldStartOpen() async {
    let delegate = PushAppDelegate()
    await delegate.receive(.openAsk(askID: "ask-two", voice: false))
    #expect(delegate.waitingCount == 1)
    let router = attach(delegate)
    #expect(delegate.waitingCount == 0)
    #expect(router.pendingAsk?.askID == "ask-two")
    #expect(router.takeAsk()?.askID == "ask-two")
    #expect(router.pendingAsk == nil)
  }

  @Test("a cold start: a button answers at once, with no root attached, and queues nothing")
  func coldStartAnswer() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.twoOptions)
    let delegate = PushAppDelegate()
    delegate.askAnswerer = answerer(fake: fake)
    await delegate.receive(.answerAsk(askID: "ask-two", choice: AskChoice(option: "deploy"), destructive: false))
    #expect(delegate.waitingCount == 0)
    #expect(try await fake.ask(id: "ask-two").answer?.option == "deploy")
  }

  @Test("a destructive button on a locked phone opens the ask instead of answering")
  func destructiveLockedOpens() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { AskSamples.now })
    await fake.seed(AskSamples.fiveOptions)
    let delegate = PushAppDelegate()
    delegate.askAnswerer = answerer(fake: fake, unlocked: false)
    let router = attach(delegate)
    await delegate.receive(.answerAsk(askID: "ask-five", choice: AskChoice(option: "discard"), destructive: true))
    #expect(try await fake.ask(id: "ask-five").state == .open)
    #expect(router.pendingAsk?.askID == "ask-five")
  }

  @Test("a silent closing push is no ask push and no memo push")
  func closingPushIsNoRoute() {
    let info: [AnyHashable: Any] = ["aps": ["content-available": 1], "askClosed": "ask-two"]
    #expect(NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: info) == nil)
    #expect(AskNotification.closedAskID(in: info) == "ask-two")
  }
}
