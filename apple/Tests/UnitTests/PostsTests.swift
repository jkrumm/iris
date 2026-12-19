import Foundation
import IrisCore
import Testing
import UserNotifications

@testable import Iris

/// Posts an agent put into a conversation: the unread marks, the badge, the read mark and what a push opens.
@MainActor
@Suite("Posts")
struct PostsTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let model: HistoryModel
  let threadID = "p"

  init() {
    model = HistoryModel(client: client)
  }

  private func post(_ id: String, age: TimeInterval, body: String = "Done.") -> Memo {
    var memo = MemoFactory.memo(id, age: age, summary: nil, replyText: body, threadId: threadID)
    memo.from = "Reports"
    memo.transcript = nil
    return memo
  }

  private func seedConversation(unread: Int) async {
    let memos = [post("p", age: 120), post("q", age: 60)]
    for memo in memos { await client.seed(MemoFactory.detail(memo)) }
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: threadID, kind: "hermes", title: "Weekly report", createdAt: memos[0].createdAt,
          updatedAt: memos[1].updatedAt, lastMemoId: "q", unread: unread),
        memos: memos, messages: []))
  }

  @Test("a conversation with unread posts is one unread row under its own title, and the tab badge counts it")
  func unreadRow() async throws {
    await seedConversation(unread: 2)
    await model.load()

    let row = try #require(model.memos.first)
    #expect(model.memos.count == 1 && row.hasUnreadPosts && row.conversation?.unread == 2)
    #expect(row.listHeadline == "Weekly report")
    #expect(model.isUnread(row))
    #expect(model.unreadChats == 1)
  }

  @Test("a post is unread by the server's mark alone, never by what this device opened")
  func postsFollowTheMark() async throws {
    await seedConversation(unread: 0)
    await model.load()

    let row = try #require(model.memos.first)
    #expect(!row.hasUnreadPosts && !model.isUnread(row))
    #expect(model.unreadChats == 0)
  }

  @Test("setting the read mark clears the row and the badge, and asks the server once")
  func markRead() async {
    await seedConversation(unread: 2)
    await model.load()

    await model.markRead(thread: threadID)

    #expect(model.memos.first?.hasUnreadPosts == false)
    #expect(model.unreadChats == 0)
    #expect(await client.calls.filter { $0 == .markThreadRead(id: threadID) }.count == 1)
  }

  @Test("another device's mark clears the row from the event alone")
  func readElsewhere() async {
    await seedConversation(unread: 1)
    await model.load()
    #expect(model.unreadChats == 1)

    await model.handle(.threadUpdated(ThreadEvent(id: threadID, unread: 0)))

    #expect(model.memos.first?.hasUnreadPosts == false)
    #expect(model.unreadChats == 0)
  }

  @Test("a post that lands reads the list again: the row is unread and the badge counts it")
  func postLands() async {
    await seedConversation(unread: 0)
    await model.load()
    #expect(model.unreadChats == 0)

    await seedConversation(unread: 1)
    let loads = model.loadsFinished
    await model.handle(.threadUpdated(ThreadEvent(id: threadID, unread: 1)))
    #expect(model.loadsFinished > loads, "the list was read again")

    #expect(model.memos.first?.hasUnreadPosts == true)
    #expect(model.unreadChats == 1)
  }

  @Test("the badge outlives the list's scope: another scope's rows do not clear it")
  func badgeSurvivesScope() async {
    await seedConversation(unread: 1)
    await model.load()
    model.select(scope: .transcripts)
    await model.load()

    #expect(model.memos.isEmpty)
    #expect(model.unreadChats == 1)
  }

  @Test("a conversation of another server is not counted: a switch of the connection drops the counts")
  func serverSwitch() async {
    var server: String? = "a"
    let switching = HistoryModel(client: client, serverKey: { server })
    await seedConversation(unread: 1)
    await switching.load()
    #expect(switching.unreadChats == 1)

    // The new server does not answer: nothing of the old one stays counted.
    server = "b"
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listMemos)
    await switching.load(quiet: true)

    #expect(switching.unreadChats == 0)
  }

  @Test("a deleted conversation is not counted any more")
  func deletedConversation() async throws {
    await seedConversation(unread: 1)
    await model.load()
    #expect(model.unreadChats == 1)

    var deleted = try #require(model.memos.first)
    deleted.deletedAt = MemoFactory.now
    model.place(deleted)

    #expect(model.unreadChats == 0)
  }

  // MARK: Push

  @Test(
    "a post's push opens its conversation by the memo it names, and shows no banner while that conversation is open")
  func push() {
    let info: [AnyHashable: Any] = [
      "aps": ["thread-id": "memo", "category": "MEMO_DONE"], "memo": "q", "thread": threadID,
    ]
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: info)
        == .open(ConversationLink(memoID: "q")))
    #expect(NotificationRoute.presentationOptions(for: info, onScreenThreadID: threadID).isEmpty)
    #expect(NotificationRoute.presentationOptions(for: info, onScreenThreadID: "other") == [.banner, .sound])
  }
}
