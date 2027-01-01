import Foundation

/// The chat of the software factory a memo's words go to.
public enum FactoryTarget: Sendable, Hashable, Codable {
  case chat(Int)
  /// A new chat, for a product (its slug) or for none.
  case newChat(product: String?)
}

extension FactoryTarget {
  /// The wire's `to` for the target; `nil` for a new chat of no product, which `to` cannot say.
  public var receiver: MemoReceiver? {
    switch self {
    case .chat(let chat): .chat(chat)
    case .newChat(let product): product.map(MemoReceiver.product)
    }
  }
}

/// `iris://record?to=factory[&chat=<n>|&product=<slug>]`: record now, and send the words to that chat. With neither, the
/// take is a plain transcript whose screen then asks for the chat.
public struct FactoryRecordLink: Sendable, Equatable {
  /// `nil` for the bare address.
  public let target: FactoryTarget?

  public init(target: FactoryTarget? = nil) {
    self.target = target
  }

  /// `nil` for any other address, and for one whose chat or product cannot be read: words must not end up in another chat
  /// than the address meant. A chat wins over a product.
  public init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == ConversationLink.scheme, components.host?.lowercased() == "record",
      components.path.isEmpty || components.path == "/"
    else { return nil }
    let items = components.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }.map { $0.value ?? "" } }
    guard value("to") == "factory" else { return nil }
    if let chat = value("chat") {
      guard let number = Int(chat), number > 0 else { return nil }
      self.init(target: .chat(number))
      return
    }
    if let product = value("product") {
      guard !product.isEmpty, product.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else {
        return nil
      }
      self.init(target: .newChat(product: product))
      return
    }
    self.init()
  }
}
