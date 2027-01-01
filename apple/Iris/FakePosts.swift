import Foundation
import IrisCore

/// A conversation an agent started (`POST /v1/posts`): two posts, the first with a table, two of them unread. `-IrisFakePosts` seeds it
/// into the fake server, as the newest conversation of History, so a UI test finds the unread row, the badge and the posts. Ids are
/// fixed so a test can open it by link.
extension SampleData {
  static let postThreadID = "5d1c8a37-2b64-4e90-a7f3-9c0e4b6d2a18"
  static let postFollowUpID = "5d1c8a37-2b64-4e90-a7f3-9c0e4b6d2a19"
  static let postTitle = "Weekly report"
  static let postSender = "Reports"
  static let postBody = """
    The week is evaluated.

    | Project | Cost |
    |-|-|
    | Server | 3.10 |
    | App | 4.25 |
    """
  static let postFollowUpBody = "One more run finished."

  /// The launch argument that seeds the posted conversation.
  static let postsArgument = "-IrisFakePosts"
  /// `-IrisFakeReadElsewhereOnSignal`: another device sets the conversation's read mark when the UI test posts
  /// ``readElsewhereSignal``, so the test sees the row unread first however slow the runner is.
  static let readElsewhereArgument = "-IrisFakeReadElsewhereOnSignal"
  static let readElsewhereSignal = "com.jkrumm.iris.fake.read-elsewhere"
  /// `-IrisFakeListDown`: every list request fails until the UI test posts `listBackSignal`.
  static let listDownArgument = "-IrisFakeListDown"
  static let listBackSignal = "com.jkrumm.iris.fake.list-back"
  /// `-IrisFakeThreadDown`: every thread request fails until the UI test posts `threadBackSignal`.
  static let threadDownArgument = "-IrisFakeThreadDown"
  static let threadBackSignal = "com.jkrumm.iris.fake.thread-back"

  static func seedPosts(_ client: FakeAPIClient, now: Date) async {
    let first = post(id: postThreadID, body: postBody, headline: postTitle, at: now.addingTimeInterval(-10_800))
    let second = post(
      id: postFollowUpID, body: postFollowUpBody, headline: postFollowUpBody, at: now.addingTimeInterval(-3_600))
    for memo in [first, second] { await client.seed(MemoDetail(memo: memo, steps: [])) }
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: postThreadID, kind: "hermes", title: postTitle, createdAt: first.createdAt, updatedAt: second.updatedAt,
          lastMemoId: second.id, unread: 2),
        memos: [first, second],
        messages: [first, second].map {
          ThreadMessage(
            memoId: $0.id, role: .agent, content: $0.replyText ?? "", createdAt: $0.createdAt, from: postSender)
        }))
  }

  private static func post(id: String, body: String, headline: String, at date: Date) -> Memo {
    Memo(
      id: id, mode: .hermes, device: "agent", startedAt: date, state: .notified, replyText: body, from: postSender,
      summary: MemoSummary(headline: headline, detail: headline, spoken: ""), threadId: postThreadID, isTyped: true,
      createdAt: date, updatedAt: date)
  }
}
