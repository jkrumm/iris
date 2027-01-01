import Foundation

/// Who gets a memo's words, the wire's `to`: `"hermes"`, a chat of the software factory or a new chat of a product.
public enum MemoReceiver: Hashable, Sendable {
  case hermes
  case chat(Int)
  case product(String)
}

extension MemoReceiver: Codable {
  private struct Chat: Codable { var chat: Int }
  private struct Product: Codable { var product: String }

  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if (try? value.decode(String.self)) == "hermes" {
      self = .hermes
    } else if let chat = try? value.decode(Chat.self) {
      self = .chat(chat.chat)
    } else {
      self = .product(try value.decode(Product.self).product)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .hermes: try value.encode("hermes")
    case .chat(let chat): try value.encode(Chat(chat: chat))
    case .product(let product): try value.encode(Product(product: product))
    }
  }
}
