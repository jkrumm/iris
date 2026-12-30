import Foundation
import Observation

/// One memo whose words go to a chat of the factory, and how far that is.
public struct FactorySend: Sendable, Hashable, Codable {
  public enum State: Sendable, Hashable, Codable {
    /// The transcript is not there yet, or has not gone out.
    case waiting
    /// The factory did not take it; it is kept and tried again.
    case kept
    case sent(chat: Int)
    /// The factory said no (its words): it is not tried again unless the user picks a chat.
    case refused(String)
    /// It did not get through within `FactorySends.lifetime`: it is not tried again unless the user picks a chat.
    case expired
  }

  public var memoID: String
  public var target: FactoryTarget
  /// The words, when they are known at the start (an action on a finished memo); else read from the memo once transcribed.
  public var text: String?
  public var since: Date
  public var state: State

  public var isPending: Bool { state == .waiting || state == .kept }
}

public protocol FactorySendStore: Sendable {
  /// Throws while the sends cannot be read, which is not the same as none.
  func load() throws -> [FactorySend]
  func save(_ sends: [FactorySend]) throws
}

/// The sends in one JSON file, so a kill or a restart loses none.
public struct FileFactorySendStore: FactorySendStore {
  private let file: DurableFile<[FactorySend]>

  public init(fileURL: URL, onProblem: @escaping DurableFile<[FactorySend]>.OnProblem = { _, _ in }) {
    file = DurableFile(url: fileURL, name: "factory-sends", onProblem: onProblem)
  }

  /// The app's own file in Application Support.
  public static func standard(
    onProblem: @escaping DurableFile<[FactorySend]>.OnProblem = { _, _ in }
  ) -> FileFactorySendStore {
    let folder =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return FileFactorySendStore(fileURL: folder.appending(path: "factory-sends.json"), onProblem: onProblem)
  }

  public func load() throws -> [FactorySend] { try file.load() ?? [] }
  public func save(_ sends: [FactorySend]) throws { try file.save(sends) }
}

// `sends` is read and written under `lock` only.
public final class InMemoryFactorySendStore: FactorySendStore, @unchecked Sendable {
  private let lock = NSLock()
  private var sends: [FactorySend] = []

  public init() {}

  public func load() -> [FactorySend] { lock.withLock { sends } }
  public func save(_ sends: [FactorySend]) { lock.withLock { self.sends = sends } }
}

/// Sends the words of memos to the factory's chats. The message's id is the memo's id, so a retry never doubles it.
@MainActor
@Observable
public final class FactorySends {
  /// A send that never found its memo, or never got through, is given up after this long, and says so.
  public static let lifetime: TimeInterval = 7 * 24 * 60 * 60
  /// Sent and refused sends stay this long, so the memo goes on saying where its words went.
  public static let historyLimit = 200
  private static let retryCeiling = 30.0

  public private(set) var sends: [String: FactorySend] = [:]
  /// Memos whose send (or whose removal, when `sends` has none) is not in the store yet.
  private var unsaved: Set<String> = []
  /// The store has been read. Until then nothing is written to it: it may hold sends of an earlier run.
  @ObservationIgnored private var isLoaded = false
  /// The factory's address, once the server has said it.
  public private(set) var base: URL?

  @ObservationIgnored private let store: any FactorySendStore
  @ObservationIgnored private let address: @MainActor () async -> URL?
  @ObservationIgnored private let makeClient: @MainActor (URL) -> any FactoryAPI
  @ObservationIgnored private let memo: @MainActor (String) async throws -> Memo
  @ObservationIgnored private let now: @Sendable () -> Date
  /// Holds the process awake while something is pending (iOS's background task); returns what ends it.
  @ObservationIgnored public var keepAwake: (@MainActor () -> @MainActor () -> Void)?
  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private var release: (@MainActor () -> Void)?
  /// A pass was asked for while one ran.
  @ObservationIgnored private var again = false
  @ObservationIgnored private var delay = 1.0
  @ObservationIgnored private var flushing = false
  /// Per chat, the message it was marked read up to since the app started (or is being marked right now).
  @ObservationIgnored private var marked: [Int: Int] = [:]

  public init(
    store: any FactorySendStore,
    address: @escaping @MainActor () async -> URL?,
    memo: @escaping @MainActor (String) async throws -> Memo,
    client: @escaping @MainActor (URL) -> any FactoryAPI = { URLSessionFactoryClient(baseURL: $0) },
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.store = store
    self.address = address
    self.memo = memo
    self.makeClient = client
    self.now = now
    loadStored()
  }

  public func send(of memoID: String) -> FactorySend? { sends[memoID] }

  /// The memo's send is held in memory only: a restart would lose it. The next `kick()` saves it again.
  public func isUnsaved(_ memoID: String) -> Bool { unsaved.contains(memoID) }

  /// The page of the chat a memo's words went to.
  public func chatURL(of send: FactorySend) -> URL? {
    guard case .sent(let chat) = send.state, let base else { return nil }
    return URLSessionFactoryClient.chatURL(base: base, chat: chat)
  }

  /// Records that the memo's words go to `target`, and starts sending. A memo that is sent already stays as it is.
  public func expect(memoID: String, target: FactoryTarget, text: String? = nil) {
    loadStored()
    if case .sent = sends[memoID]?.state { return }
    sends[memoID] = FactorySend(
      memoID: memoID, target: target, text: text ?? sends[memoID]?.text, since: now(), state: .waiting)
    unsaved.insert(memoID)
    persist()
    kick()
  }

  /// The memo was discarded.
  public func forget(memoID: String) {
    loadStored()
    guard sends.removeValue(forKey: memoID) != nil || !isLoaded else { return }
    unsaved.insert(memoID)
    persist()
  }

  /// Asks for the factory's address, so the apps know whether to offer it at all.
  public func refreshAddress() async { _ = await resolveBase() }

  public func chats() async throws(FactoryError) -> FactoryChats {
    guard let base = await resolveBase() else { throw .away }
    return try await makeClient(base).chats()
  }

  /// Marks each chat read up to its message, once per value while the app runs. Nothing is queued: without an address or an answer
  /// the mark is asked again the next time the conversation is read. The requests are a task of their own, so a screen that goes away
  /// does not cancel them.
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

  /// Sends what is pending now, and goes on trying while something is left. Saves what could not be saved before.
  public func kick() {
    loadStored()
    if !unsaved.isEmpty { persist() }
    delay = 1
    guard sends.values.contains(where: \.isPending) else { return }
    holdAwake()
    guard loop == nil else {
      Task { await flush() }
      return
    }
    loop = Task { [weak self] in
      while let self, self.sends.values.contains(where: \.isPending), !Task.isCancelled {
        await self.flush()
        guard self.sends.values.contains(where: \.isPending) else { break }
        try? await Task.sleep(for: .seconds(self.delay))
        self.delay = min(self.delay * 1.5, Self.retryCeiling)
      }
      self?.release?()
      self?.release = nil
      self?.loop = nil
    }
  }

  /// A fresh grant at each kick: an earlier one may have run out while another send stayed pending.
  private func holdAwake() {
    let earlier = release
    release = keepAwake?()
    earlier?()
  }

  /// One pass over what is pending.
  public func flush() async {
    guard !flushing else {
      again = true
      return
    }
    flushing = true
    defer { flushing = false }
    if base == nil, !sends.isEmpty { _ = await resolveBase() }
    repeat {
      again = false
      for pending in sends.values.filter(\.isPending).sorted(by: { $0.since < $1.since }) {
        await deliver(pending)
      }
    } while again
  }

  private func deliver(_ pending: FactorySend) async {
    guard now().timeIntervalSince(pending.since) < Self.lifetime else {
      return finish(pending, .expired)
    }
    var text = pending.text
    if text == nil {
      // Not on the server yet (the outbox still has it), or the server is away: the next pass asks again.
      guard let memo = try? await memo(pending.memoID) else { return }
      guard !memo.isDeleted else { return finish(pending, nil) }
      text = memo.transcript
    }
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    guard let base = await resolveBase() else { return finish(pending, .kept) }
    do throws(FactoryError) {
      let chat = try await makeClient(base).send(text, id: pending.memoID, to: pending.target)
      finish(pending, .sent(chat: chat))
    } catch {
      switch error {
      case .away: finish(pending, .kept)
      case .refused(let words): finish(pending, .refused(words))
      }
    }
  }

  /// Stores the outcome (`nil`: the memo is gone), unless the user chose another chat or discarded the memo while the request ran.
  private func finish(_ pending: FactorySend, _ state: FactorySend.State?) {
    guard sends[pending.memoID] == pending else { return }
    if let state {
      sends[pending.memoID]?.state = state
    } else {
      sends[pending.memoID] = nil
    }
    unsaved.insert(pending.memoID)
    persist()
  }

  private func resolveBase() async -> URL? {
    if let fresh = await address() { base = fresh }
    return base
  }

  /// Reads the store once. While it cannot be read, what happens here stays in memory and is merged when it can.
  private func loadStored() {
    guard !isLoaded, let stored = try? store.load() else { return }
    isLoaded = true
    for earlier in stored {
      let id = earlier.memoID
      guard unsaved.contains(id) else {
        sends[id] = earlier
        continue
      }
      // Discarded meanwhile.
      guard let current = sends[id] else { continue }
      // As in `expect`: a memo that is sent stays as it is, and words known before are kept.
      if case .sent = earlier.state {
        sends[id] = earlier
      } else if current.text == nil {
        sends[id]?.text = earlier.text
      }
    }
  }

  /// Writes every send. What cannot be written stays in memory and in `unsaved`; the store reports the failure.
  private func persist() {
    loadStored()
    guard isLoaded else { return }
    let done = sends.values.filter { !$0.isPending }.sorted { $0.since > $1.since }
    for old in done.dropFirst(Self.historyLimit) { sends[old.memoID] = nil }
    guard (try? store.save(sends.values.sorted { $0.since < $1.since })) != nil else { return }
    unsaved = []
  }
}
