/// Who gets the words of a reply in a conversation that came from a factory chat: the chat, or Hermes. The iPhone's reply bar
/// and the Mac's composer ask it here, so both say and send the same.
public struct ReplyTarget: Equatable, Sendable {
  /// The reply field says who gets the words: a server that takes `to`, and a chat here to switch to.
  public let isOffered: Bool
  /// Pictures go only to Hermes, so a reply that holds some cannot go to the chat.
  public let canSwitch: Bool
  /// The chat the reply goes to; `nil` is Hermes.
  public let chat: MemoChat?

  public init(offersChats: Bool, latestChat: MemoChat?, hasPictures: Bool, choseHermes: Bool) {
    isOffered = offersChats && latestChat != nil
    canSwitch = !hasPictures
    chat = offersChats && canSwitch && !choseHermes ? latestChat : nil
  }

  /// The wire's `to`; `nil` is Hermes, which a request says by naming none.
  public var to: MemoReceiver? { chat.map { .chat($0.number) } }
}

extension Sequence where Element == Memo {
  /// The chat of the newest turn that came from or went to one.
  public var latestChat: MemoChat? {
    var found: MemoChat?
    for memo in self where memo.chat != nil { found = memo.chat }
    return found
  }
}
