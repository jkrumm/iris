import Foundation
import os

/// What an owner chose: an option, free text or both.
public struct AskChoice: Codable, Hashable, Sendable {
  public var option: String?
  public var text: String?

  public init(option: String? = nil, text: String? = nil) {
    self.option = option
    self.text = text
  }

  var request: AnswerAskRequest { AnswerAskRequest(option: option, text: text) }
}

/// An answer the owner gave that the server has not confirmed yet. It is kept until the server answers (accepted, or the ask
/// closed first), so a lost connection never loses it.
public struct PendingAskAnswer: Codable, Hashable, Sendable {
  public var askID: String
  public var choice: AskChoice
  public var createdAt: Date
  /// The server the ask lives on (`ServerBoundAskAnswerStore` sets it).
  public var server: String?

  public init(askID: String, choice: AskChoice, createdAt: Date, server: String? = nil) {
    self.askID = askID
    self.choice = choice
    self.createdAt = createdAt
    self.server = server
  }
}

/// Where unconfirmed answers are kept. One answer per ask: a newer one replaces the older.
public protocol PendingAskAnswerStore: Sendable {
  func all() async -> [PendingAskAnswer]
  func save(_ answer: PendingAskAnswer) async
  func remove(askID: String) async
}

/// A store as the connection sees it: an answer is stamped with the server it was given to, and only that server's answers
/// come back, so a changed connection neither sends them elsewhere nor drops them.
public struct ServerBoundAskAnswerStore: PendingAskAnswerStore {
  private let base: any PendingAskAnswerStore
  private let serverKey: @Sendable () -> String?

  public init(_ base: any PendingAskAnswerStore, serverKey: @escaping @Sendable () -> String?) {
    self.base = base
    self.serverKey = serverKey
  }

  public func all() async -> [PendingAskAnswer] {
    let key = serverKey()
    return await base.all().filter { $0.server == key }
  }

  public func save(_ answer: PendingAskAnswer) async {
    var stamped = answer
    stamped.server = serverKey()
    await base.save(stamped)
  }

  public func remove(askID: String) async { await base.remove(askID: askID) }
}

/// Keeps pending answers in memory (tests, previews, fake data).
public actor InMemoryPendingAskAnswerStore: PendingAskAnswerStore {
  private var answers: [String: PendingAskAnswer] = [:]

  public init(_ answers: [PendingAskAnswer] = []) {
    self.answers = Dictionary(answers.map { ($0.askID, $0) }, uniquingKeysWith: { _, new in new })
  }

  public func all() -> [PendingAskAnswer] { answers.values.sorted { $0.createdAt < $1.createdAt } }
  public func save(_ answer: PendingAskAnswer) { answers[answer.askID] = answer }
  public func remove(askID: String) { answers[askID] = nil }
}

/// Keeps pending answers in one JSON file, so they survive a relaunch.
public actor FilePendingAskAnswerStore: PendingAskAnswerStore {
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "ask-answers")
  private let url: URL
  private var answers: [String: PendingAskAnswer]?

  public init(url: URL) {
    self.url = url
  }

  public func all() -> [PendingAskAnswer] {
    load().values.sorted { $0.createdAt < $1.createdAt }
  }

  public func save(_ answer: PendingAskAnswer) {
    var current = load()
    current[answer.askID] = answer
    write(current)
  }

  public func remove(askID: String) {
    var current = load()
    guard current.removeValue(forKey: askID) != nil else { return }
    write(current)
  }

  private func load() -> [String: PendingAskAnswer] {
    if let answers { return answers }
    var loaded: [String: PendingAskAnswer] = [:]
    if let data = try? Data(contentsOf: url) {
      do {
        let list = try IrisJSON.makeDecoder().decode([PendingAskAnswer].self, from: data)
        loaded = Dictionary(list.map { ($0.askID, $0) }, uniquingKeysWith: { _, new in new })
      } catch {
        Self.logger.error("pending answers unreadable: \(String(describing: error), privacy: .public)")
      }
    }
    answers = loaded
    return loaded
  }

  private func write(_ current: [String: PendingAskAnswer]) {
    answers = current
    do {
      let list = current.values.sorted { $0.createdAt < $1.createdAt }
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try IrisJSON.makeEncoder().encode(list).write(to: url, options: .atomic)
    } catch {
      Self.logger.error("pending answers not saved: \(String(describing: error), privacy: .public)")
    }
  }
}

/// Sends one pending answer and settles the store. The one place that decides which failures keep an answer.
public enum AskAnswerDelivery {
  public enum Outcome: Hashable, Sendable {
    /// The server took the answer: the ask as it is now.
    case answered(Ask)
    /// The ask was closed first (another device, a lapse, a withdraw): the ask as it stands. 409.
    case closed(Ask)
    /// The server cannot be reached or did not answer cleanly; the answer stays in the store to be sent later.
    case kept
    /// The server refused the answer (400, 403) and it is dropped; with `gone`, the ask no longer exists (404).
    case refused(gone: Bool)
  }

  public static func deliver(_ pending: PendingAskAnswer, api: any APIClient, store: any PendingAskAnswerStore) async
    -> Outcome
  {
    do {
      let ask = try await api.answerAsk(id: pending.askID, request: pending.choice.request)
      await store.remove(askID: pending.askID)
      return .answered(ask)
    } catch APIError.askClosed(_, let ask) {
      await store.remove(askID: pending.askID)
      return .closed(ask)
    } catch let error as APIError {
      guard isLost(error) else {
        await store.remove(askID: pending.askID)
        if case .server(let status, _) = error { return .refused(gone: status == 404) }
        return .refused(gone: false)
      }
      return .kept
    } catch {
      // Cancellation: the request may or may not have arrived; the answer stays, and a resend settles it with a 409.
      return .kept
    }
  }

  /// Sends every pending answer (a reconnect, a launch). Answers that stay kept are tried again by the next call.
  public static func flush(api: any APIClient, store: any PendingAskAnswerStore) async -> [String: Outcome] {
    var outcomes: [String: Outcome] = [:]
    for pending in await store.all() {
      outcomes[pending.askID] = await deliver(pending, api: api, store: store)
    }
    return outcomes
  }

  /// A failure that says nothing about the answer itself: the network, a server error, a token to fix, or an answer that
  /// is not the server's (a proxy, a login page, a server mid-deploy). Only a contract error body refuses it.
  private static func isLost(_ error: APIError) -> Bool {
    switch error {
    case .transport, .unauthorized, .decoding, .unexpectedStatus: true
    case .server(let status, _): status == 408 || status == 429 || status >= 500
    case .askClosed, .missingSegments, .unknownImages, .tooLarge, .notScripted: false
    }
  }
}
