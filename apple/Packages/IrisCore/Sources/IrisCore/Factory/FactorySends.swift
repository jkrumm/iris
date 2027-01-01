import Foundation
import OSLog
import Observation

/// One memo whose words were sent to a chat by hand ("Send to a chat"), and how that went.
public struct FactorySend: Sendable, Hashable {
  public enum State: Sendable, Hashable {
    case sending
    case sent(chat: Int)
    /// The factory did not answer: nothing was sent.
    case away
    /// The factory said no (its words).
    case refused(String)
  }

  public var memoID: String
  public var target: FactoryTarget
  public var text: String
  public var state: State
}

/// A send of the queue earlier versions kept in `factory-sends.json`: read once, sent once, then the file goes.
private struct LeftoverSend: Codable {
  enum State: Codable {
    case waiting, kept
    case sent(chat: Int)
    case refused(String)
    case expired
  }

  var memoID: String
  var target: FactoryTarget
  var text: String?
  var since: Date
  var state: State
}

/// The factory as the screens see it: its address, its chats, the read marks, and the one send of a finished transcript. The
/// message's id is the memo's id, so a Retry never doubles it. Nothing is kept or retried on its own: a memo that goes to a
/// chat when it is recorded names its receiver (`to`) and the server delivers it.
@MainActor
@Observable
public final class FactorySends {
  public private(set) var sends: [String: FactorySend] = [:]
  /// The factory's address, once the server has said it.
  public private(set) var base: URL?
  /// A memo may name a factory chat as its receiver (`to`).
  public private(set) var offersChats: Bool
  /// A transcript recorded for a chat that no address named: its screen opens the chat picker once.
  public var pickerMemoID: String?

  @ObservationIgnored private let address: @MainActor () async -> URL?
  @ObservationIgnored private let chatsCapability: @MainActor () -> Bool
  @ObservationIgnored private let makeClient: @MainActor (URL) -> any FactoryAPI
  /// Per chat, the message it was marked read up to since the app started (or is being marked right now).
  @ObservationIgnored private var marked: [Int: Int] = [:]
  /// The running requests, by memo (tests await them).
  @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]

  public init(
    address: @escaping @MainActor () async -> URL?,
    offersChats: @escaping @MainActor () -> Bool = { false },
    client: @escaping @MainActor (URL) -> any FactoryAPI = { URLSessionFactoryClient(baseURL: $0) }
  ) {
    self.address = address
    chatsCapability = offersChats
    self.offersChats = offersChats()
    self.makeClient = client
  }

  public func send(of memoID: String) -> FactorySend? { sends[memoID] }

  /// The page of the chat a memo's words went to.
  public func chatURL(of send: FactorySend) -> URL? {
    guard case .sent(let chat) = send.state, let base else { return nil }
    return URLSessionFactoryClient.chatURL(base: base, chat: chat)
  }

  /// Sends the words once. A memo that is sent or on its way stays as it is.
  public func send(memoID: String, target: FactoryTarget, text: String) {
    switch sends[memoID]?.state {
    case .sending, .sent: return
    case .away, .refused, nil: break
    }
    sends[memoID] = FactorySend(memoID: memoID, target: target, text: text, state: .sending)
    running[memoID] = Task { await deliver(memoID) }
  }

  /// The Retry under a send that failed.
  public func retry(memoID: String) {
    guard let send = sends[memoID] else { return }
    self.send(memoID: memoID, target: send.target, text: send.text)
  }

  /// Waits until the send of `memoID` has ended.
  public func settled(memoID: String) async {
    await running[memoID]?.value
  }

  /// The memo was discarded.
  public func forget(memoID: String) {
    sends[memoID] = nil
    if pickerMemoID == memoID { pickerMemoID = nil }
  }

  /// Fetches the factory's address and capability again.
  public func refreshAddress() async { _ = await resolveBase() }

  public func chats() async throws(FactoryError) -> FactoryChats {
    guard let base = await resolveBase() else { throw .away }
    return try await makeClient(base).chats()
  }

  /// The chat or product `receiver` names, as the factory's list calls it, else its number or slug.
  public func name(of receiver: MemoReceiver) async -> String {
    let list = try? await chats()
    switch receiver {
    case .hermes: return "Hermes"
    case .chat(let chat): return list?.threads.first { $0.thread == chat }?.title ?? "#\(chat)"
    case .product(let product): return list?.on.first { $0.product == product }?.name ?? product
    }
  }

  /// Marks each chat read up to the message, once per value for the life of the app. A factory that has no address or does not
  /// answer the mark is asked again the next time the conversation is read. The requests are a task of their own, so a screen
  /// that goes away does not cancel them.
  public func markRead(_ marks: [Int: Int]) async {
    await Task {
      for (chat, message) in marks.sorted(by: { $0.key < $1.key }) {
        await markRead(chat: chat, upTo: message)
      }
    }.value
  }

  private func markRead(chat: Int, upTo message: Int) async {
    let earlier = marked[chat]
    guard message > earlier ?? 0, let base = await resolveBase(), message > marked[chat] ?? 0 else { return }
    marked[chat] = message
    do throws(FactoryError) {
      try await makeClient(base).markRead(chat: chat, upTo: message)
    } catch {
      if marked[chat] == message { marked[chat] = earlier }
    }
  }

  /// After the queue went: each send still pending in `file` is sent once. What cannot be sent yet (no factory address or
  /// answer, a memo that is not on the server or has no transcript) stays in the file for the next launch; the file goes with
  /// the last of it. A memo that still has no words after the queue's 7 days is dropped, as the queue did. A file that does
  /// not decode is left where it is.
  public func sendLeftovers(
    // swiftlint:disable:previous cyclomatic_complexity - one decision in order, a split for the number alone hides it
    file: URL = FactorySends.leftoverFile, now: Date = Date(), memo: @MainActor (String) async throws -> Memo
  ) async {
    guard let data = try? Data(contentsOf: file),
      let entries = try? JSONDecoder().decode([LeftoverSend].self, from: data)
    else { return }
    var left: [LeftoverSend] = []
    for entry in entries {
      switch entry.state {
      case .waiting, .kept: break
      case .sent, .refused, .expired: continue
      }
      let fresh = now.timeIntervalSince(entry.since) < 7 * 24 * 60 * 60
      var known = entry.text
      if known == nil {
        do {
          let found = try await memo(entry.memoID)
          if found.isDeleted { continue }
          known = found.transcript
        } catch APIError.server(status: 404, body: _) {
          // Still in the outbox, or gone.
        } catch {
          left.append(entry)
          continue
        }
      }
      guard let text = known, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        if fresh { left.append(entry) }
        continue
      }
      send(memoID: entry.memoID, target: entry.target, text: text)
      await settled(memoID: entry.memoID)
      if sends[entry.memoID]?.state == .away { left.append(entry) }
    }
    // A write that fails leaves the old file: the memo's id keeps a second send from doubling.
    do {
      if left.isEmpty {
        try FileManager.default.removeItem(at: file)
      } else {
        try JSONEncoder().encode(left).write(to: file, options: .atomic)
      }
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "factory").error(
        "\(file.lastPathComponent, privacy: .public) could not be written: \(String(describing: error), privacy: .private)"
      )
    }
  }

  /// Where the queue of earlier versions was kept.
  public nonisolated static var leftoverFile: URL {
    let folder =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return folder.appending(path: "factory-sends.json")
  }

  private func deliver(_ memoID: String) async {
    guard let send = sends[memoID] else { return }
    let state: FactorySend.State
    if let base = await resolveBase() {
      do throws(FactoryError) {
        state = .sent(chat: try await makeClient(base).send(send.text, id: memoID, to: send.target))
      } catch {
        switch error {
        case .away: state = .away
        case .refused(let words): state = .refused(words)
        }
      }
    } else {
      state = .away
    }
    // The memo may have been discarded meanwhile.
    if sends[memoID] != nil { sends[memoID]?.state = state }
  }

  private func resolveBase() async -> URL? {
    let fresh = await address()
    offersChats = chatsCapability()
    if let fresh { base = fresh }
    return base
  }
}
