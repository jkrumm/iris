import Foundation

/// An open or ended chat, as the factory's list answers it. Only what the picker shows.
public struct FactoryChat: Sendable, Hashable, Decodable, Identifiable {
  public var thread: Int
  public var title: String
  public var product: String?
  public var endedAt: String?
  /// An ISO time the factory sends with each chat; the newest goes on top of the picker.
  public var since: String?

  public var id: Int { thread }

  public init(thread: Int, title: String, product: String? = nil, endedAt: String? = nil, since: String? = nil) {
    self.thread = thread
    self.title = title
    self.product = product
    self.endedAt = endedAt
    self.since = since
  }
}

/// A product a new chat may be started for.
public struct FactoryProduct: Sendable, Hashable, Decodable, Identifiable {
  public var product: String
  public var name: String

  public var id: String { product }

  public init(product: String, name: String) {
    self.product = product
    self.name = name
  }
}

public struct FactoryChats: Sendable, Hashable, Decodable {
  public var threads: [FactoryChat]
  public var on: [FactoryProduct]

  public init(threads: [FactoryChat], on: [FactoryProduct]) {
    self.threads = threads
    self.on = on
  }

  /// The chats that can be written to without opening them again, newest `since` first, one without it last.
  public var open: [FactoryChat] {
    // The factory's times share one ISO form in UTC, so their text sorts as they do.
    threads.filter { $0.endedAt == nil }.sorted { ($0.since ?? "") > ($1.since ?? "") }
  }
}

public enum FactoryError: Error, Sendable, Equatable {
  /// No answer, or one that another try may change (a server error, a device the factory does not take writes from).
  case away
  /// The factory read the message and said no; its own words.
  case refused(String)
}

/// The things Iris asks of the factory, through its Console door on the tailnet: a write from there is the owner's.
public protocol FactoryAPI: Sendable {
  func chats() async throws(FactoryError) -> FactoryChats
  /// Stores `text` as a message of the chat, or begins one; the same `id` again answers the stored message. Returns the
  /// chat's number.
  func send(_ text: String, id: String, to target: FactoryTarget) async throws(FactoryError) -> Int
  /// Marks the chat read up to `message`; the factory never moves the mark back.
  func markRead(chat: Int, upTo message: Int) async throws(FactoryError)
}

private struct Refusal: Decodable {
  var error: String
}

public struct URLSessionFactoryClient: FactoryAPI {
  private let baseURL: URL
  private let session: URLSession

  private let encode: @Sendable (any Encodable) throws -> Data

  public init(
    baseURL: URL, session: URLSession = URLSession(configuration: .ephemeral),
    encode: @escaping @Sendable (any Encodable) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    self.baseURL = baseURL
    self.session = session
    self.encode = encode
  }

  /// The page of a chat, the way back to it.
  public static func chatURL(base: URL, chat: Int) -> URL {
    base.appending(path: "chats").appending(path: String(chat))
  }

  public func chats() async throws(FactoryError) -> FactoryChats {
    try await answer(FactoryChats.self, for: request("v1/threads"))
  }

  public func send(_ text: String, id: String, to target: FactoryTarget) async throws(FactoryError) -> Int {
    struct Message: Encodable {
      var id: String
      var text: String
      var product: String?
    }
    struct Stored: Decodable {
      var thread: Int
    }
    var request: URLRequest
    var message = Message(id: id, text: text)
    switch target {
    case .chat(let chat):
      request = self.request("v1/threads/\(chat)/messages")
    case .newChat(let product):
      request = self.request("v1/threads")
      message.product = product
    }
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try body(message)
    return try await answer(Stored.self, for: request).thread
  }

  public func markRead(chat: Int, upTo message: Int) async throws(FactoryError) {
    struct Mark: Encodable {
      var n: Int
    }
    struct Stored: Decodable {}
    var request = self.request("v1/threads/\(chat)/read")
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try body(Mark(n: message))
    _ = try await answer(Stored.self, for: request)
  }

  /// A message that cannot be encoded is refused here: sent with an empty body it would read as the factory's fault.
  private func body(_ value: some Encodable) throws(FactoryError) -> Data {
    do {
      return try encode(value)
    } catch {
      throw .refused(error.localizedDescription)
    }
  }

  private func request(_ path: String) -> URLRequest {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.timeoutInterval = 15
    return request
  }

  private func answer<T: Decodable>(_ type: T.Type, for request: URLRequest) async throws(FactoryError) -> T {
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw .away
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 200..<300:
      guard let value = try? JSONDecoder().decode(type, from: data) else { throw .away }
      return value
    case 400, 404, 409, 413, 422:
      // A 404 with no body of the factory's is a door that does not lead to it, not an answer about the chat.
      guard let refusal = try? JSONDecoder().decode(Refusal.self, from: data) else { throw .away }
      throw .refused(refusal.error)
    default:
      throw .away
    }
  }
}
