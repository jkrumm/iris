import Foundation
import Testing

@testable import IrisCore

@Suite("AskNotification")
struct AskNotificationTests {
  private func userInfo(
    options: [[String: Any]] = [
      ["id": "wait", "label": "Wait", "destructive": false], ["id": "deploy", "label": "Deploy", "destructive": false],
      ["id": "discard", "label": "Discard", "destructive": true],
    ], text: String = "optional"
  ) -> [AnyHashable: Any] {
    [
      "aps": ["alert": ["title": "builder", "body": "Deploy build 1742?"], "category": "ASK"],
      "ask": ["id": "ask-1", "options": options, "text": text] as [String: Any],
    ]
  }

  @Test("the ask object of a push is read, anything else is not an ask")
  func parses() throws {
    let body = try #require(AskNotification.body(in: userInfo()))
    #expect(body.id == "ask-1")
    #expect(body.options.map(\.id) == ["wait", "deploy", "discard"])
    #expect(body.options.map(\.destructive) == [false, false, true])
    #expect(AskNotification.body(in: ["memo": "m1"]) == nil)
    #expect(AskNotification.body(in: ["ask": ["id": " ", "options": [], "text": "none"] as [String: Any]]) == nil)
    #expect(AskNotification.body(in: ["ask": "ask-1"]) == nil)
  }

  @Test("an option's action identifier carries the option id and reads back")
  func identifiers() {
    #expect(AskNotification.optionActionID("deploy.now-2") == "ASK.option.deploy.now-2")
    #expect(AskNotification.optionID(fromActionID: "ASK.option.deploy.now-2") == "deploy.now-2")
    #expect(AskNotification.optionID(fromActionID: "ASK.option.") == nil)
    #expect(AskNotification.optionID(fromActionID: AskNotification.replyAction) == nil)
  }

  @Test("the closing push names its ask, a notice names the ask it belongs to")
  func closedAndNotice() {
    #expect(AskNotification.closedAskID(in: ["askClosed": "ask-1", "aps": ["content-available": 1]]) == "ask-1")
    #expect(AskNotification.closedAskID(in: ["askClosed": ""]) == nil)
    #expect(AskNotification.closedAskID(in: userInfo()) == nil)
    #expect(AskNotification.noticeAskID(in: [AskNotification.noticeKey: "ask-1"]) == "ask-1")
    #expect(AskNotification.noticeAskID(in: userInfo()) == nil)
  }

  @Test("a closed ask takes away its banner by collapse id and by payload, and no other ask's")
  func removal() {
    let ids = AskNotification.deliveredIdentifiers(
      closing: "ask-1",
      among: [
        (identifier: "random-uuid", userInfo: userInfo()),
        (identifier: "other", userInfo: ["ask": ["id": "ask-2", "options": [], "text": "none"] as [String: Any]]),
        (identifier: "memo", userInfo: ["memo": "m1"]),
      ])
    #expect(ids == ["ask-1", "random-uuid"])
  }

  @Test("the content comes from the alert and the ask object")
  func content() throws {
    let content = try #require(
      AskNotificationContent(title: "builder", body: "Deploy build 1742?", userInfo: userInfo()))
    #expect(content.from == "builder")
    #expect(content.question == "Deploy build 1742?")
    #expect(content.options.map(\.id) == ["wait", "deploy", "discard"])
    #expect(content.text == .allowed)
    #expect(AskNotificationContent(title: "x", body: "y", userInfo: ["memo": "m1"]) == nil)
  }

  @Test("three options and text: three option buttons, then Answer and Answer by voice")
  func threeOptionButtons() throws {
    let content = try #require(AskNotificationContent(title: "builder", body: "?", userInfo: userInfo()))
    #expect(
      content.buttons.map(\.identifier) == [
        "ASK.option.wait", "ASK.option.deploy", "ASK.option.discard", AskNotification.replyAction,
        AskNotification.voiceAction,
      ])
    #expect(content.buttons[2].kind == .option(id: "discard", label: "Discard", destructive: true))
    #expect(content.hiddenOptionCount == 0)
  }

  @Test("an ask without text has no text input and no voice entry; five options show four buttons")
  func limits() throws {
    let five = (1...5).map { ["id": "o\($0)", "label": "Option \($0)", "destructive": false] as [String: Any] }
    let content = try #require(
      AskNotificationContent(title: "builder", body: "?", userInfo: userInfo(options: five, text: "none")))
    #expect(content.buttons.count == 4)
    #expect(content.buttons.allSatisfy { if case .option = $0.kind { true } else { false } })
    #expect(content.hiddenOptionCount == 1)
  }

  @Test("an ask that takes only text has a text input and a voice entry and no option button")
  func textOnly() throws {
    let content = try #require(
      AskNotificationContent(title: "reports", body: "Focus?", userInfo: userInfo(options: [], text: "required")))
    #expect(content.buttons.map(\.identifier) == [AskNotification.replyAction, AskNotification.voiceAction])
  }

  @Test("the fetched ask brings the recommended option first, the details, the context and the fallback")
  func enriches() throws {
    var content = try #require(AskNotificationContent(title: "builder", body: "?", userInfo: userInfo()))
    var ask = AskSamples.twoOptions
    ask.id = "ask-1"
    content.enrich(with: ask)
    #expect(content.options.first?.recommended == true)
    #expect(content.options.first?.detail != nil)
    #expect(content.context == ask.context)
    #expect(content.fallback == ask.fallback)
    #expect(content.buttons.first?.identifier == AskNotification.optionActionID(content.options[0].id))
  }

  @Test("an ask that closed meanwhile, or another ask, changes nothing")
  func enrichIgnored() throws {
    var content = try #require(AskNotificationContent(title: "builder", body: "?", userInfo: userInfo()))
    let before = content
    var closed = AskSamples.twoOptions
    closed.id = "ask-1"
    closed.state = .answered
    content.enrich(with: closed)
    content.enrich(with: AskSamples.twoOptions)
    #expect(content == before)
  }
}
