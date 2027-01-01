import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("Handoff")
struct HandoffTests {
  private let server = ConnectionCredentials(urlText: "https://iris.example.com", token: "test-token")

  private func activity(serverKey: String) -> NSUserActivity {
    let activity = NSUserActivity(activityType: ConversationActivity.type)
    ConversationActivity(memoID: "one", serverKey: serverKey).write(to: activity)
    return activity
  }

  /// A production root that has not run `start()`, as on a cold start.
  private func makeRoot() -> CompositionRoot {
    CompositionRoot(arguments: [], credentials: InMemoryCredentialStore(server))
  }

  @Test("an activity of this server opens the conversation, before the start is complete")
  func opens() throws {
    let root = makeRoot()
    root.continueActivity(activity(serverKey: try #require(server?.serverKey)))
    #expect(root.router.pending?.link == ConversationLink(memoID: "one"))
    #expect(root.router.pending?.source == "handoff")
  }

  @Test("an activity of another server opens nothing and says so")
  func otherServer() {
    let root = makeRoot()
    root.continueActivity(activity(serverKey: "ffffff"))
    #expect(root.router.pending == nil)
    #expect(root.router.announcement?.message == "This conversation is on another server.")
  }

  @Test("the open conversation is offered, one that waits in the outbox is not")
  func offered() {
    let root = CompositionRoot(arguments: ["-IrisFakeCapture"], credentials: InMemoryCredentialStore())
    #expect(
      root.threadModel(for: MemoFactory.memo("one")).handoff == ConversationActivity(memoID: "one", serverKey: "fake"))
    let waiting = Memo.outgoingTake(MemoID(), startedAt: MemoFactory.now)
    #expect(root.threadModel(for: waiting).handoff == nil)
  }
}
