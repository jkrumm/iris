import Foundation
import Testing

@testable import IrisCore

@Suite("Conversation activity")
struct ConversationActivityTests {
  private let conversation = ConversationActivity(memoID: "memo-1", serverKey: "a1b2c3")

  private func activity(
    type: String = ConversationActivity.type, userInfo: [String: String]? = nil
  ) -> NSUserActivity {
    let activity = NSUserActivity(activityType: type)
    conversation.write(to: activity)
    if let userInfo { activity.userInfo = userInfo }
    return activity
  }

  @Test("what one device writes the other reads")
  func roundTrip() {
    #expect(ConversationActivity(activity()) == conversation)
    #expect(
      ConversationActivity.arrival(of: activity(), serverKey: "a1b2c3")
        == .open(ConversationLink(memoID: "memo-1")))
  }

  @Test("the user info is the memo id and the server key, nothing else")
  func userInfo() {
    #expect(activity().userInfo?.count == 2)
    #expect(Set(conversation.userInfo.values) == ["memo-1", "a1b2c3"])
  }

  @Test("it is offered by Handoff only, and its title names no conversation")
  func eligibility() {
    let activity = activity()
    #expect(activity.isEligibleForHandoff)
    #expect(!activity.isEligibleForSearch && !activity.isEligibleForPublicIndexing)
    #expect(activity.title == "Iris")
  }

  @Test("a key of another server opens nothing")
  func foreignServer() {
    #expect(ConversationActivity.arrival(of: activity(), serverKey: "ffffff") == .otherServer)
  }

  @Test("a missing id and another type are refused")
  func refused() {
    let withoutID = activity(userInfo: ["server": "a1b2c3"])
    let emptyID = activity(userInfo: ["memo": "", "server": "a1b2c3"])
    let otherType = activity(type: "com.example.other")
    for refused in [withoutID, emptyID, otherType] {
      #expect(ConversationActivity.arrival(of: refused, serverKey: "a1b2c3") == nil)
    }
  }

  @Test("both apps list the type in their Info file", arguments: ["Iris", "IrisMac"])
  func listed(app: String) throws {
    var apple = URL(filePath: #filePath)
    for _ in 0..<5 { apple.deleteLastPathComponent() }
    let data = try Data(contentsOf: apple.appending(path: "\(app)/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(plist["NSUserActivityTypes"] as? [String] == [ConversationActivity.type])
  }
}
