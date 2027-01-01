import Foundation
import Observation

/// The share sheet's state: what was shared (up to six pictures, one web link, text, one PDF as its text), the words the user adds,
/// the model chip and the send. It uploads the pictures and posts the memo itself, so nothing waits for the app. The memo is written down before the
/// first request (`PendingShareStore`): a failure keeps the sheet and the text, and a retry is the same memo (the server creates by
/// id), with the pictures it has already taken not sent twice.
@MainActor
@Observable
public final class ShareModel {
  public enum Phase: Equatable, Sendable {
    case editing
    case sending
    /// The server has the memo; the sheet confirms and closes.
    case sent
    case failed(Failure)
  }

  /// Why a send did not go through. The words are the view's.
  public enum Failure: Equatable, Sendable {
    /// No answer: no connection, a timeout, the server down.
    case offline
    /// The factory did not answer a send to one of its chats.
    case factoryAway
    /// The token is not accepted (revoked or mistyped).
    case unauthorized
    /// The server said no; `reason` is its message.
    case rejected(reason: String)
  }

  /// A record older than this belongs to another moment: its uploads are gone from the server too.
  public static let pendingLifetime: TimeInterval = 24 * 60 * 60

  public var text = ""
  /// The preset the user picked, a preset id; `nil` leaves it to the server (its default).
  public var chosenPreset: String?
  public private(set) var link: URL?
  /// The text another app handed over.
  public private(set) var sharedText = ""
  /// Why a shared file is not in the memo.
  public private(set) var refusal: SharedDocument.Refusal?
  private var loadedDocument: SharedDocument?
  private var isDocumentRemoved = false
  /// The PDF the memo carries as text.
  public var document: SharedDocument? { isDocumentRemoved ? nil : loadedDocument }
  /// The pictures, reduced one at a time as they are read.
  public let tray = AttachmentTray()
  public private(set) var phase: Phase = .editing
  /// The items are still being read.
  public private(set) var isLoading = false
  /// A chat of the factory instead of Hermes; `nil` sends a memo. A chat takes words and links, no pictures.
  public var destination: FactoryTarget?
  /// The chats to choose from, once the factory answered; `nil` offers none.
  public private(set) var factoryChats: FactoryChats?

  @ObservationIgnored private let client: (any APIClient)?
  @ObservationIgnored private let presets: PresetStore?
  @ObservationIgnored private let store: any PendingShareStore
  @ObservationIgnored private let language: String?
  @ObservationIgnored private let words: ShareWords
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private let makeID: @Sendable () -> String
  @ObservationIgnored private var pending: PendingShare?
  @ObservationIgnored private let makeFactory: (@Sendable () async -> (any FactoryAPI)?)?
  @ObservationIgnored private var factory: (any FactoryAPI)?
  /// The reference the server gave each picture, so a retry sends only what is missing.
  @ObservationIgnored private var uploaded: [UUID: String] = [:]

  /// - Parameters:
  ///   - client: `nil` when no connection is saved: the sheet says so and sends nothing.
  ///   - isKeychainUnreadable: There is no client because the saved connection could not be read.
  ///   - language: The app's language (a BCP 47 tag), which words the line Hermes gets for a memo of pictures alone.
  public init(
    client: (any APIClient)?, isKeychainUnreadable: Bool = false, presets: PresetStore? = nil,
    store: any PendingShareStore = InMemoryPendingShareStore(),
    language: String? = nil, words: ShareWords = .english, now: @escaping @Sendable () -> Date = { Date() },
    makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    factory: (@Sendable () async -> (any FactoryAPI)?)? = nil
  ) {
    self.makeFactory = factory
    self.client = client
    self.isKeychainUnreadable = isKeychainUnreadable
    self.presets = presets
    self.store = store
    self.language = language
    self.words = words
    self.now = now
    self.makeID = makeID
  }

  public var hasConnection: Bool { client != nil }
  public let isKeychainUnreadable: Bool

  public var offersFactory: Bool { factoryChats != nil && tray.count == 0 && tray.preparing == 0 }

  public func refreshFactory() async {
    guard let factory = await makeFactory?() else { return }
    self.factory = factory
    factoryChats = try? await factory.chats()
  }

  // MARK: Items

  /// Reads what the system shared: pictures reduced one by one (an extension has little memory), a PDF's text, the link and text.
  /// A record of an earlier try on the same items brings its text and model back.
  public func load(_ providers: [NSItemProvider]) async {
    isLoading = true
    defer { isLoading = false }
    for provider in providers {
      guard let input = await ShareItemLoader.read(ProviderBox(provider: provider)) else { continue }
      await add(input)
    }
    adoptPending()
  }

  /// Adds one item as already read (also tests and previews).
  public func add(_ input: ShareInput) async {
    switch input {
    case .image(let data): await tray.add(data)
    case .pdf(.success(let document)): if loadedDocument == nil { loadedDocument = document }
    case .pdf(.failure(let refusal)): self.refusal = refusal
    case .unreadable: refusal = .unreadable
    case .link(let url):
      if link == nil { link = url } else if link != url { addText(url.absoluteString) }
    case .text(let text): addText(text)
    }
  }

  private func addText(_ text: String) {
    sharedText = sharedText.isEmpty ? text : sharedText + "\n\n" + text
  }

  /// Takes the PDF out of the memo.
  public func removeDocument() {
    isDocumentRemoved = true
  }

  /// Opens the record of an earlier try on the same items, if there is one that is still fresh.
  public func adoptPending() {
    guard let stored = try? store.load() else { return }
    let current = fingerprint
    guard stored.fingerprint == current, now().timeIntervalSince(stored.startedAt) < Self.pendingLifetime else {
      store.clear()
      return
    }
    pending = stored
    if text.isEmpty { text = stored.text }
    if chosenPreset == nil { chosenPreset = stored.preset }
  }

  private var fingerprint: String {
    PendingShare.fingerprint(link: link, pictures: tray.pictures, text: sharedText, document: loadedDocument)
  }

  public func remove(picture id: UUID) async {
    await tray.remove(id)
    uploaded[id] = nil
  }

  // MARK: Presets

  public var presetCatalog: PresetCatalog { presets?.catalog ?? PresetCatalog() }
  public var shownPreset: ModelPreset? { presetCatalog.shown(chosen: chosenPreset) }
  public var presetOptions: [PresetOption] { presetCatalog.options(chosen: chosenPreset) }
  public var isPresetAboveDefault: Bool { shownPreset.map(presetCatalog.isAboveDefault) ?? false }
  /// The chip is there when the server has presets.
  public var offersPreset: Bool { !presetCatalog.isEmpty }

  public func refreshPresets() async {
    await presets?.refresh()
  }

  // MARK: Send

  /// What the memo says: the user's words, then what another app handed over, quoted (`SharedMaterial`).
  var memoText: String { composition.text }

  /// The last page of the PDF that is sent, when the memo cannot carry all of it.
  public var lastPageSent: Int? { composition.lastPage }

  private var composition: (text: String, lastPage: Int?) {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let material = SharedMaterial(text: sharedText, document: document, link: link)
    guard !material.isEmpty else { return (typed, nil) }
    let head = typed.isEmpty ? "" : typed + "\n\n"
    let composed = material.composed(
      budget: CreateTextMemoRequest.maxTextCharacters - head.unicodeScalars.count, words: words)
    return (head + composed.quoted, composed.lastPage)
  }

  /// Unicode code points, as the server counts them.
  public var characterCount: Int { memoText.unicodeScalars.count }

  public var isOverLimit: Bool { characterCount > CreateTextMemoRequest.maxTextCharacters }

  public var hasContent: Bool {
    link != nil || tray.count > 0 || !sharedText.isEmpty || document != nil
      || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public var canSend: Bool {
    hasConnection && hasContent && !isOverLimit && !isLoading && tray.preparing == 0 && phase != .sending
      && phase != .sent && (destination == nil || tray.count == 0)
  }

  /// Uploads the pictures that the server does not have yet, then creates the memo. The outcome is `phase`: `.sent`, or `.failed`
  /// with everything still in place for another try.
  public func send() async {
    guard canSend, let client else { return }
    phase = .sending
    var record =
      pending
      ?? PendingShare(
        id: makeID(), startedAt: Self.wholeSeconds(now()),
        fingerprint: fingerprint)
    record.text = text
    record.preset = chosenPreset
    if let destination {
      return await send(record, to: destination)
    }
    do {
      var refs: [String] = []
      for picture in tray.pictures {
        if let ref = uploaded[picture.id] {
          refs.append(ref)
          continue
        }
        // The record is written before the first request of this memo, so a kill in the middle loses nothing. One that cannot be
        // written does not hold the send back: the sheet still has everything.
        pending = record
        try? store.save(record)
        let image = try await client.uploadImage(data: picture.jpeg, contentType: "image/jpeg")
        uploaded[picture.id] = image.ref
        refs.append(image.ref)
      }
      let text = memoText
      let preset = wirePreset
      let body = [text, preset ?? "", refs.joined(separator: ",")].joined(separator: "\u{1F}")
      // The server answers another body for a known id with a 409: a retry whose words changed is a new memo.
      if let attempted = record.attempted, attempted != body {
        record.id = makeID()
        record.startedAt = Self.wholeSeconds(now())
      }
      record.attempted = body
      pending = record
      try? store.save(record)
      let request = CreateTextMemoRequest(
        id: record.id, mode: .hermes, startedAt: record.startedAt, text: text, preset: preset,
        images: refs.isEmpty ? nil : refs, language: refs.isEmpty ? nil : language)
      do {
        _ = try await client.createTextMemo(request)
      } catch APIError.unreadableMemo {
        // The server has it; only its answer is new to this build.
      }
      store.clear()
      pending = nil
      phase = .sent
    } catch is CancellationError {
      phase = .editing
    } catch {
      if case APIError.unknownImages = error { uploaded = [:] }
      phase = .failed(Self.failure(of: error))
    }
  }

  /// The words as a message of a factory chat. A retry carries the same id, so the factory stores it once; changed words or
  /// another chat are a new message.
  private func send(_ pendingRecord: PendingShare, to destination: FactoryTarget) async {
    var record = pendingRecord
    let text = memoText
    let body = [text, String(describing: destination)].joined(separator: "\u{1F}")
    if let attempted = record.attempted, attempted != body {
      record.id = makeID()
      record.startedAt = Self.wholeSeconds(now())
    }
    record.attempted = body
    pending = record
    try? store.save(record)
    guard let factory else {
      phase = .failed(.factoryAway)
      return
    }
    do throws(FactoryError) {
      _ = try await factory.send(text, id: record.id, to: destination)
      store.clear()
      pending = nil
      phase = .sent
    } catch {
      switch error {
      case .away: phase = .failed(.factoryAway)
      case .refused(let reason): phase = .failed(.rejected(reason: reason))
      }
    }
  }

  /// What the request carries: the pick, or nothing for a pick the server no longer has.
  private var wirePreset: String? {
    guard let presets else { return chosenPreset }
    return presets.catalog.wireID(for: chosenPreset)
  }

  private static func wholeSeconds(_ date: Date) -> Date {
    Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
  }

  static func failure(of error: any Error) -> Failure {
    switch error {
    case APIError.transport: .offline
    case APIError.unauthorized: .unauthorized
    case APIError.server(_, let body): .rejected(reason: body.message)
    case APIError.unknownImages(let message, _): .rejected(reason: message)
    case APIError.tooLarge(let message, _): .rejected(reason: message)
    case APIError.unexpectedStatus(let status): .rejected(reason: "HTTP \(status)")
    default: .offline
    }
  }
}
