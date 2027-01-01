import Foundation
import IrisCapture
import IrisCore
import Observation

/// What opens the composer: a new memo, or a reply that continues a thread (`POST /v1/memos/text` takes `threadId`).
struct ComposerRequest: Identifiable, Equatable {
  let id = UUID()
  var threadId: String?

  /// A reply into a thread screen: it continues through Hermes.
  static func reply(toThread id: String) -> ComposerRequest {
    ComposerRequest(threadId: id)
  }

}

/// The typed-memo composer: text and two send targets (Hermes, Transcribe). The send hands the text to the outbox, which creates the memo by id
/// (idempotent on the server) and keeps trying until it has: the sheet closes either way, with the memo, or with
/// "queued" when the server could not be reached.
@Observable
final class ComposerModel {
  var text = "" {
    didSet { if text != oldValue, !isMoving { keepTyped() } }
  }
  /// The pictures that go with the text (at most six). Hermes memos only: Transcribe runs no model that could see them.
  let tray = AttachmentTray()
  let threadId: String?
  /// The preset the user picked, a preset id; `nil` leaves it to the server (the default for a new memo, the conversation's for a
  /// reply). A composer is one send, so the next one starts at the default again.
  var chosenPreset: String? {
    didSet { if chosenPreset != oldValue { keepTyped() } }
  }
  /// The preset the conversation runs on (a reply's composer); the owner of the screen sets it from the thread it shows.
  var conversationPreset: String?
  /// A factory chat the words go to instead of Hermes (a reply from the conversation's bar).
  var receiver: MemoReceiver?
  private(set) var isSending = false
  /// The conversation the last send opened: the new memo of a Hermes send, a stand-in while it still waits in the outbox. `nil`
  /// for a reply into a thread, a text that is only saved and a send that was refused.
  private(set) var conversation: Memo?
  /// The stand-in of a memo the last send left in the outbox.
  private(set) var outgoing: Memo?
  /// Why the last send was refused (the outbox could not be opened, or the server said no for good); the text stays. Cleared
  /// by the next send.
  private(set) var failure: String?

  /// The sheet opened on a draft kept from before.
  private(set) var openedOnDraft = false

  /// Where the text is kept past the life of the sheet, and the server it is kept for (read as the sheet opens).
  private let drafts: DraftStore?
  private let draftServer: String?
  private let draftPlace: DraftStore.Place
  /// Text out of the field and not delivered yet, in front of what the field shows and behind it; the kept draft holds it too.
  @ObservationIgnored private var outBefore = ""
  @ObservationIgnored private var outAfter = ""
  @ObservationIgnored private var isMoving = false
  private let outbox: OutboxService
  /// The presets of the connected server; `nil` leaves the composer without a chip.
  private let presets: PresetStore?
  private let now: () -> Date
  private let makeID: () -> MemoID

  /// - Parameter place: where the draft is kept, when that is not the thread's (or the new memo's) own place.
  init(
    request: ComposerRequest, outbox: OutboxService, presets: PresetStore? = nil,
    now: @escaping () -> Date = { Date() },
    makeID: @escaping () -> MemoID = { MemoID() }, drafts: DraftStore? = nil, serverKey: String? = nil,
    place: DraftStore.Place? = nil
  ) {
    self.drafts = drafts
    draftServer = serverKey
    threadId = request.threadId
    draftPlace = place ?? request.threadId.map(DraftStore.Place.conversation) ?? .newMemo
    self.outbox = outbox
    self.presets = presets
    self.now = now
    self.makeID = makeID
    // Set in `init`, so no `didSet` writes it back.
    if let kept = drafts?.draft(server: serverKey, places: [draftPlace]) {
      _text = kept.text
      _chosenPreset = kept.preset
      openedOnDraft = true
    }
  }

  /// Shows `text` in the field while `before` and `after` are out of it (a send or a lookup holds them). The kept draft stays
  /// the whole of it, so a quit meanwhile loses nothing; a call without them lets them go.
  func show(_ text: String, before: String = "", after: String = "") {
    outBefore = before
    outAfter = after
    isMoving = true
    self.text = text
    isMoving = false
    keepTyped()
    // The field no longer shows all of it: a kill from here on must find it in the file.
    drafts?.flush()
  }

  /// A lookup holds what was in the field.
  var isTextHeld: Bool { !outBefore.isEmpty }

  private func keepTyped() {
    let whole = [outBefore, text, outAfter].filter { !$0.isEmpty }.joined(separator: "\n")
    drafts?.save(.init(text: whole, preset: chosenPreset), server: draftServer, place: draftPlace)
  }

  /// The presets of the server, empty for one without presets (no chip).
  var presetCatalog: PresetCatalog { presets?.catalog ?? PresetCatalog() }

  /// The preset the memo runs on if sent now.
  var shownPreset: ModelPreset? { presetCatalog.shown(chosen: chosenPreset, conversation: conversationPreset) }

  var presetOptions: [PresetOption] { presetCatalog.options(chosen: chosenPreset, conversation: conversationPreset) }

  var isPresetAboveDefault: Bool { shownPreset.map(presetCatalog.isAboveDefault) ?? false }

  /// The chip is for a memo Hermes answers: a Transcribe memo runs no model, and a server without presets offers none.
  var offersPreset: Bool { !presetCatalog.isEmpty }

  /// Asks the server for its presets again (the sheet opened): a cached list may be old.
  func refreshPresets() async {
    await presets?.refresh()
  }

  /// What the request carries. A composer built without presets (a reply's sender, which was handed the id already) sends the id as
  /// it is; one with presets drops an id the server no longer has.
  private var wirePreset: String? {
    guard let presets else { return chosenPreset }
    return presets.catalog.wireID(for: chosenPreset)
  }

  /// A reply into a thread continues through Hermes only (the server refuses `threadId` with Transcribe).
  var offersTranscribe: Bool { threadId == nil }

  var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Unicode code points, as the server counts them.
  var characterCount: Int { trimmedText.unicodeScalars.count }

  var isOverLimit: Bool { characterCount > CreateTextMemoRequest.maxTextCharacters }

  /// Text or a picture, nothing over the limit and no picture still being reduced.
  var canSend: Bool {
    (characterCount > 0 || tray.count > 0) && !isOverLimit && !isSending && tray.preparing == 0
  }

  /// Pictures go only to Hermes: the server refuses them in a Transcribe memo.
  var canTranscribe: Bool { canSend && tray.isEmpty }

  /// Cancel closes the sheet and would drop the answer of a send that is already on the wire.
  var canCancel: Bool { !isSending }

  /// Hands the text over as a memo of `mode`; nil when there is nothing to send, `mode` is Transcribe in a thread reply, the
  /// outbox refused it or the server did for good (``failure`` says so).
  func send(mode: MemoMode = .hermes) async -> SendOutcome? {
    guard canSend, mode == .hermes || (offersTranscribe && tray.isEmpty) else { return nil }
    isSending = true
    failure = nil
    conversation = nil
    defer { isSending = false }
    let pictures = tray.take()
    let submission = TextSubmission(
      id: makeID(), mode: mode, text: trimmedText, threadId: threadId, startedAt: now(),
      preset: mode == .transcribe || receiver != nil ? nil : wirePreset, to: receiver, pictures: pictures)
    let outcome = await outbox.submitText(submission)
    switch outcome {
    case .refused:
      tray.restore(pictures)
      failure = String(
        localized: "Could not queue the memo. Your text is still here.",
        comment: "Composer error when the outbox is closed")
      return nil
    case .stalled(let reason):
      // The server will say no again: the sheet stays open with the text, and the reason tells what to change.
      tray.restore(pictures)
      failure = String(
        localized: "The server refused it: \(reason). Your text is still here.",
        comment: "Composer error when the server refused the memo for good")
      return nil
    case .sent, .queued, .delivered:
      if outcome == .queued { outgoing = .outgoingText(submission) }
      // The next new memo starts at the default again; a reply keeps its pick, which is the conversation's preset from now on.
      if threadId == nil { chosenPreset = nil }
      // Gone once it is out; text typed while it went out stays kept.
      if let kept = drafts?.draft(server: draftServer, places: [draftPlace]),
        kept.text.trimmingCharacters(in: .whitespacesAndNewlines) == submission.text
      {
        drafts?.remove(server: draftServer, places: [draftPlace])
        // A kill after the send must not bring the sent text back.
        drafts?.flush()
      }
      if threadId == nil, mode == .hermes {
        if case .sent(let memo) = outcome {
          conversation = memo
        } else {
          conversation = .outgoingText(submission)
        }
      }
      return outcome
    }
  }
}
