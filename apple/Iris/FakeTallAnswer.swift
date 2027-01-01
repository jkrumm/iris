import Foundation
import IrisCore

/// A long conversation whose newest answer is taller than the screen (`-IrisFakeTallAnswer`), for the UI test of where a
/// conversation opens.
extension SampleData {
  static let tallAnswerArgument = "-IrisFakeTallAnswer"
  static let tallThreadID = "9b2f4c61-0d7a-4f3e-9a58-6c1e2b84d7f5"

  static func seedTallAnswer(_ client: FakeAPIClient, now: Date) async {
    let long = (["The first line of the long answer."] + (1...40).map { "Paragraph \($0) of the long answer." })
      .joined(separator: "\n\n")
    let replies = ["Noted.", "Done.", "Yes.", long]
    let memos = replies.indices.map { index in
      let date = now.addingTimeInterval(Double(index - replies.count) * 60)
      return Memo(
        id: "\(tallThreadID.dropLast())\(index)", mode: .hermes, device: "iphone", startedAt: date, state: .notified,
        replyText: replies[index],
        summary: MemoSummary(headline: "A long answer", detail: "A long answer", spoken: ""), threadId: tallThreadID,
        isTyped: true, createdAt: date, updatedAt: date)
    }
    for memo in memos { await client.seed(MemoDetail(memo: memo, steps: [])) }
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: tallThreadID, kind: "hermes", title: "A long answer", createdAt: memos[0].createdAt,
          updatedAt: memos[replies.count - 1].updatedAt, lastMemoId: memos[replies.count - 1].id),
        memos: memos,
        messages: memos.flatMap { memo in
          [
            ThreadMessage(memoId: memo.id, role: .user, content: "Question", createdAt: memo.createdAt),
            ThreadMessage(memoId: memo.id, role: .assistant, content: memo.replyText ?? "", createdAt: memo.createdAt),
          ]
        }))
  }
}
