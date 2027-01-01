import Foundation
import IrisCore
import Testing

@Suite("ReplyTarget")
struct ReplyTargetTests {
  private let chat = MemoChat(number: 12, message: 1, title: "Ship", url: "https://example.com/chats/12")

  @Test("a reply goes to the chat; switched to Hermes, it names none")
  func chatOrHermes() {
    let toChat = ReplyTarget(offersChats: true, latestChat: chat, hasPictures: false, choseHermes: false)
    #expect(toChat.isOffered && toChat.canSwitch && toChat.chat == chat && toChat.to == .chat(12))
    let toHermes = ReplyTarget(offersChats: true, latestChat: chat, hasPictures: false, choseHermes: true)
    #expect(toHermes.isOffered && toHermes.chat == nil && toHermes.to == nil)
  }

  @Test("nothing is offered without the capability or without a chat")
  func notOffered() {
    for target in [
      ReplyTarget(offersChats: false, latestChat: chat, hasPictures: false, choseHermes: false),
      ReplyTarget(offersChats: true, latestChat: nil, hasPictures: false, choseHermes: false),
    ] {
      #expect(!target.isOffered && target.to == nil)
    }
  }

  @Test("with pictures the reply goes to Hermes and cannot be switched")
  func pictures() {
    let target = ReplyTarget(offersChats: true, latestChat: chat, hasPictures: true, choseHermes: false)
    #expect(target.isOffered && !target.canSwitch && target.to == nil)
  }
}
