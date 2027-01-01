import Foundation
import OSLog
import Observation

/// The share sheet's state: what was shared (up to six pictures, one web link, text, one PDF as its text; or one recording, which
/// is uploaded as a memo's segments and can just be transcribed), the words the user adds,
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
    /// A recording's parts could not be written.
    case cannotPrepare
    /// The server said no; `reason` is its message.
    case rejected(reason: String)
  }

  /// Where a recording's upload stands.
  public enum AudioStep: Equatable, Sendable {
    /// The parts are being written.
    case preparing
    case sending(part: Int, of: Int)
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
  /// The shared recording. With one, the sheet offers `audioMode` instead of words and a factory chat.
  public private(set) var audio: SharedAudio?
  public private(set) var audioRefusal: SharedAudio.Refusal?
  /// `.transcribe` gives the text back, `.hermes` asks Iris about it.
  public var audioMode: MemoMode = .transcribe
  public private(set) var audioStep: AudioStep?
  /// Cancel is cleaning up.
  public private(set) var isDiscarding = false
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
  /// Where a recording is copied to and its parts are written.
  @ObservationIgnored private let audioDirectory: URL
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
    factory: (@Sendable () async -> (any FactoryAPI)?)? = nil,
    audioDirectory: URL = FileManager.default.temporaryDirectory.appending(path: "iris-share-audio")
  ) {
    self.audioDirectory = audioDirectory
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

  public var offersFactory: Bool { factoryChats != nil && audio == nil && tray.count == 0 && tray.preparing == 0 }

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
      let box = ProviderBox(provider: provider)
      guard let input = await ShareItemLoader.read(box, audioDirectory: audioDirectory) else { continue }
      await add(input)
    }
    await adoptPending()
  }

  /// Adds one item as already read (also tests and previews).
  public func add(_ input: ShareInput) async {
    switch input {
    case .image(let data): await tray.add(data)
    case .pdf(.success(let document)): if loadedDocument == nil { loadedDocument = document }
    case .pdf(.failure(let refusal)): self.refusal = refusal
    case .audio(.success(let recording)): if audio == nil { audio = recording }
    case .audio(.failure(let refusal)): audioRefusal = refusal
    case .unreadable: refusal = .unreadable
    case .link(let url):
      if link == nil { link = url } else if link != url { addText(url.absoluteString) }
    case .text(let text): addText(text)
    }
  }

  /// A record that cannot be written does not hold a send back (the sheet still has everything), so it is only logged.
  private func writeDown(_ record: PendingShare) {
    do {
      try store.save(record)
    } catch {
      Logger(subsystem: "com.jkrumm.iris", category: "share").error(
        "pending-share.json could not be written: \(String(describing: error), privacy: .private)")
    }
  }

  private func addText(_ text: String) {
    sharedText = sharedText.isEmpty ? text : sharedText + "\n\n" + text
  }

  /// Takes the PDF out of the memo.
  public func removeDocument() {
    isDocumentRemoved = true
  }

  /// Opens the record of an earlier try on the same items, if there is one that is still fresh. Another record goes, with its
  /// unfinished memo, and so do the files of other recordings.
  public func adoptPending() async {
    let found: PendingShare?
    do {
      found = try store.load()
    } catch {
      // A record that cannot be read now is not none: its parts stay.
      return
    }
    guard let stored = found else {
      SharedAudio.purge(audioDirectory, keeping: audio)
      return await deleteNoted()
    }
    let current = fingerprint
    guard stored.fingerprint == current, now().timeIntervalSince(stored.startedAt) < Self.pendingLifetime else {
      // Noted before the record goes, so a server that does not answer now is asked again by a later share.
      if stored.audio != nil { unfinished.add(stored.id) }
      store.clear()
      SharedAudio.purge(audioDirectory, keeping: audio)
      // A record of this recording that is too old takes its parts too, never the copy just made.
      if stored.fingerprint == current { audio?.removeParts(in: audioDirectory) }
      await deleteNoted()
      return
    }
    SharedAudio.purge(audioDirectory, keeping: audio)
    await deleteNoted()
    pending = stored
    if stored.audio != nil, let mode = stored.attempted.flatMap(MemoMode.init(rawValue:)) { audioMode = mode }
    if text.isEmpty { text = stored.text }
    if chosenPreset == nil { chosenPreset = stored.preset }
  }

  private var fingerprint: String {
    PendingShare.fingerprint(
      link: link, pictures: tray.pictures, text: sharedText, document: loadedDocument, audio: audio)
  }

  /// The memos that still have to be deleted.
  private var unfinished: UnfinishedMemos { UnfinishedMemos(directory: audioDirectory) }

  private func deleteNoted() async {
    guard let client else { return }
    for id in unfinished.ids {
      do {
        try await deleteUnfinished(id: id, with: client)
        unfinished.remove(id)
      } catch APIError.transport {
        // One without an answer is enough: the rest waits too.
        return
      } catch {
        // The note stays for a later share.
      }
    }
  }

  /// Deletes the memo of a recording that was never completed. A memo the server has in full is left alone. Throws while the
  /// memo may still be there.
  private func deleteUnfinished(id: String, with client: any APIClient) async throws {
    do {
      guard try await client.memo(id: id).memo.state == .receiving else { return }
      _ = try await client.deleteMemo(id: id)
    } catch APIError.server(_, let body) where body.error == .notFound || body.error == .badState {
      // Not there, or past deleting.
    }
  }

  /// Cancel: the copy and the parts go, and the memo if one was created. A memo that cannot be deleted now stays on record, so
  /// the next share takes it along.
  public func discard() async {
    guard audio != nil, !isDiscarding else { return }
    isDiscarding = true
    SharedAudio.purge(audioDirectory)
    guard let record = pending, record.audio != nil, let client else { return }
    do {
      _ = try await client.deleteMemo(id: record.id)
    } catch APIError.server(_, let body) where body.error == .notFound || body.error == .badState {
      // Not there, or past deleting.
    } catch {
      return
    }
    store.clear()
    pending = nil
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
    audio != nil || link != nil || tray.count > 0 || !sharedText.isEmpty || document != nil
      || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public var canSend: Bool {
    hasConnection && hasContent && !isOverLimit && !isLoading && tray.preparing == 0 && phase != .sending
      && phase != .sent && !isDiscarding && (destination == nil || tray.count == 0)
  }

  /// Uploads the pictures that the server does not have yet, then creates the memo. The outcome is `phase`: `.sent`, or `.failed`
  /// with everything still in place for another try.
  public func send() async {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    guard canSend, let client else { return }
    phase = .sending
    var record =
      pending
      ?? PendingShare(
        id: makeID(), startedAt: Self.wholeSeconds(now()),
        fingerprint: fingerprint)
    record.text = text
    record.preset = chosenPreset
    if let audio {
      return await send(record, recording: audio, with: client)
    }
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
        writeDown(record)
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
      writeDown(record)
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

  /// A recording as a memo: create, send the parts the server does not have, complete. Each step is safe to repeat; another
  /// action, or parts that are gone after a memo was begun, make it a new memo.
  private func send(_ pendingRecord: PendingShare, recording: SharedAudio, with client: any APIClient) async {
    // swiftlint:disable:previous cyclomatic_complexity function_body_length - one decision in order, a split for the number alone hides it
    var record = pendingRecord
    defer { audioStep = nil }
    let mode = audioMode
    var parts = recording.parts(in: audioDirectory)
    if record.audio != nil, record.attempted != mode.rawValue || parts == nil {
      // Without an answer the record keeps the old id, so the next try still finds that memo.
      do {
        try await deleteUnfinished(id: record.id, with: client)
      } catch {
        phase = .failed(Self.failure(of: error))
        return
      }
      record.id = makeID()
      record.startedAt = Self.wholeSeconds(now())
      record.audio = nil
    }
    if parts == nil {
      audioStep = .preparing
      do {
        parts = try await recording.encode(in: audioDirectory)
      } catch let refusal as SharedAudio.Refusal {
        audio = nil
        audioRefusal = refusal
        phase = .editing
        return
      } catch is CancellationError {
        phase = .editing
        return
      } catch {
        // A full disk and the like: the file is fine, and Retry writes the parts again.
        phase = .failed(.cannotPrepare)
        return
      }
    }
    guard let parts else { return }
    var progress = record.audio ?? PendingShare.AudioProgress()
    func keep() {
      record.audio = progress
      pending = record
      writeDown(record)
    }
    record.attempted = mode.rawValue
    keep()
    let preset = mode == .hermes ? wirePreset : nil
    do {
      do {
        _ = try await client.createMemo(
          CreateMemoRequest(id: record.id, mode: mode, startedAt: record.startedAt, preset: preset))
      } catch APIError.unreadableMemo {
        // The server has it; only its answer is new to this build.
      }
      for index in parts.indices.dropFirst(progress.sentParts) {
        audioStep = .sending(part: index + 1, of: parts.count)
        try await client.uploadSegment(memoID: record.id, index: index, data: Data(contentsOf: parts[index]))
        progress.sentParts = index + 1
        keep()
      }
      do {
        _ = try await client.completeMemo(
          id: record.id, request: CompleteMemoRequest(segmentCount: parts.count, preset: preset))
      } catch APIError.unreadableMemo {
        // As above.
      }
      store.clear()
      pending = nil
      SharedAudio.purge(audioDirectory)
      phase = .sent
    } catch is CancellationError {
      phase = .editing
    } catch {
      switch error {
      case APIError.missingSegments:
        progress.sentParts = 0
        keep()
      case APIError.server(_, let body) where body.error == .notFound || body.error == .badState:
        // The memo is gone: the next try is a new one.
        record.attempted = ""
        keep()
      default: break
      }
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
    writeDown(record)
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
    case APIError.missingSegments(let message, _): .rejected(reason: message)
    case APIError.unexpectedStatus(let status): .rejected(reason: "HTTP \(status)")
    default: .offline
    }
  }
}
