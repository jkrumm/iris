import Foundation
import IrisCore
import IrisUI
import SwiftUI

/// How a memo reads in a list row: one place for the headline fallback, the state wording and the status color.
extension Memo {
  var rowHeadline: String {
    if state == .receiving {
      return String(localized: "Recording…", comment: "Row headline while the take is still recording")
    }
    if let headline = summary?.headline { return headline }
    if let transcript { return Self.clipped(transcript) }
    if state == .failed, let error { return error }
    return String(localized: "Processing…", comment: "Row headline while the memo has no transcript yet")
  }

  /// Whether `title` only repeats `text`: it is the text, or its start clipped to a headline ("…"). A screen with both shows the
  /// text and leaves the title out.
  static func title(_ title: String, repeats text: String) -> Bool {
    func words(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    let clipped = words(title).hasSuffix("…")
    let head = words(title).trimmingCharacters(in: CharacterSet(charactersIn: "…. ")).localizedLowercase
    let body = words(text).localizedLowercase
    guard !head.isEmpty, body.hasPrefix(head) else { return false }
    // A clipped headline ends anywhere (the clip falls on a word boundary, a long word is cut inside it); any other title must
    // end where a word of the text ends, so "Plan" is not a repeat of "Planung für Freitag".
    guard !clipped, body.count > head.count else { return true }
    let next = body[body.index(body.startIndex, offsetBy: head.count)]
    return !next.isLetter && !next.isNumber
  }

  /// The longest a transcript reads as a headline: the server's own clip for an alert (`transcriptSummary`).
  static let headlineLimit = 60

  /// `text` on one line, cut to ``headlineLimit`` characters with an ellipsis when it is longer. The cut falls on a word
  /// boundary, so a headline never ends mid-word ("Pull Reques…"); one unbroken word longer than the limit is cut inside it.
  static func clipped(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard line.count > headlineLimit else { return line }
    let head = line.prefix(headlineLimit)
    let endsAtWord = line[head.endIndex].isWhitespace
    let cut = !endsAtWord ? head.lastIndex(where: \.isWhitespace).map { head[..<$0] } ?? head : head
    return cut.trimmingCharacters(in: .whitespaces) + "…"
  }

  /// A step that failed for good but that the memo does not need: `notified` with no summary (the server skips a failed
  /// `summarize` and finishes the memo). Only `summarize` is optional.
  nonisolated func isSkippedOptionalStep(_ step: MemoStep) -> Bool {
    step == .summarize && state == .notified && summary == nil
  }

  /// The longest a kind label reads: the wire's own limit, in code points.
  nonisolated static let kindLimit = 24

  /// A known kind ("answer", "note", "task", "github issue", "chat") by its localized name; any other kind as the
  /// server's alert writes it: the first character upper-cased, the rest as sent ("deep dive" becomes "Deep dive"), at
  /// most ``kindLimit`` code points.
  nonisolated static func capitalizedKind(_ kind: String) -> String {
    if let name = KindPalette.localizedName(forKind: kind) { return name }
    let trimmed = kind.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first else { return "" }
    let text = first.uppercased() + trimmed.dropFirst()
    return String(String.UnicodeScalarView(text.unicodeScalars.prefix(kindLimit)))
  }

  /// Hermes classified the memo (a free-form kind: data, never localized).
  var hasKind: Bool {
    !(kind?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
  }

  /// What the memo is: Hermes' kind; an old memo without one reads its route (the tab name for a herdr tab); a
  /// transcript-only memo "Transcript"; a Hermes memo not yet classified "Hermes".
  var kindLabel: String {
    if hasKind, let kind { return Self.capitalizedKind(kind) }
    if mode == .transcribe { return String(localized: "Transcript", comment: "Kind label of a transcript-only memo") }
    switch route {
    case nil: return String(localized: "Hermes", comment: "Kind label of a memo Hermes has not classified")
    case "tab", "herdr":
      return destinationRef ?? String(localized: "Tab", comment: "Route name of an old memo for a herdr tab")
    case "journal": return String(localized: "Journal", comment: "Route name of an old memo")
    case "chat": return String(localized: "Chat", comment: "Route name of an old memo")
    case "hermes": return String(localized: "Hermes", comment: "Kind label of a memo Hermes has not classified")
    case let route?: return route.capitalized
    }
  }

  /// The glyph on the kind chip: a transcript-only memo has no kind to tag.
  var kindIcon: String {
    mode == .transcribe && !hasKind ? "text.alignleft" : "tag.fill"
  }

  /// The kind's dot on a History row.
  var kindDotColor: Color {
    guard mode != .transcribe || hasKind else { return Theme.Ink.faint }
    return KindPalette.color(forKind: hasKind ? kind : route)
  }

  /// The clock time on a History row; the day sits in the section header.
  var timeText: String {
    createdAt.formatted(date: .omitted, time: .shortened)
  }

  /// Settled memos show the kind and the audio length, a failed memo the coloured state, memos the pipeline is still
  /// driving show the kind and "Acting". A memo whose take has not ended (`receiving`) shows "Recording" with a red dot and no kind.
  /// An old memo parked at `needs_route` (done, never routed) reads "Not delivered". The list wire carries no cost.
  var rowStatus: HistoryRowStatus {
    switch state {
    case .receiving:
      .recording(
        label: String(localized: "Recording", comment: "History row status while the take is still recording"),
        color: Theme.Status.bad)
    case .needsRoute:
      .alert(
        label: String(localized: "Not delivered", comment: "History row status of an old memo that was never routed"),
        color: Theme.Status.neutral)
    case .failed:
      .alert(
        label: failedStep.map { String(localized: "Failed · \($0.title)", comment: "History row status") }
          ?? String(localized: "Failed", comment: "History row status"),
        color: Theme.Status.bad)
    case .notified:
      .settled(kind: kindLabel, dot: kindDotColor, duration: audioSeconds.map(DurationText.string(seconds:)))
    default:
      .inFlight(kind: kindLabel, dot: kindDotColor, label: stepLabel, progress: stepProgress)
    }
  }

  /// The step the pipeline is on, in the words of a running row. The state says which one: the list wire carries no step timeline.
  var stepLabel: String {
    switch state {
    case .received:
      String(localized: "Transcribing", comment: "History row status while the recording is turned into text")
    case .transcribed, .routed:
      mode == .transcribe
        // swiftlint:disable:next void_function_in_ternary - the ternary gives a value, the rule misreads an implicit return
        ? String(localized: "Summarizing", comment: "History row status while the headline is written")
        : String(localized: "Acting", comment: "History row status")
    case .acted:
      String(localized: "Summarizing", comment: "History row status while the headline is written")
    case .summarized:
      String(localized: "Notifying", comment: "History row status while the push goes out")
    default:
      String(localized: "Acting", comment: "History row status")
    }
  }

  /// How many of the pipeline's steps the memo's state says are done: the list wire carries no step timeline, and
  /// the state is enough for the dashes on an in-flight row.
  var stepProgress: StepProgress {
    let total = PipelineSteps.shown(for: mode).count
    let completed =
      switch state {
      case .receiving, .received, .failed: 0
      case .transcribed, .needsRoute, .routed: 1
      case .acted, .summarized: total - 1
      case .notified: total
      }
    return StepProgress(completed: completed, total: total)
  }

  /// The grey line under the headline: what to do about a failure or a parked memo, else the summary's first line.
  var rowSecondary: String? {
    switch state {
    case .failed:
      let retry = PipelineSteps.retryable(for: self).last.map {
        String(localized: "retry from \($0.title)", comment: "History row hint")
      }
      let parts = [error == rowHeadline ? nil : error, retry].compactMap { $0 }
      return parts.isEmpty ? nil : parts.joined(separator: " — ")
    default:
      return summary?.detail.split(whereSeparator: \.isNewline).first.map(String.init)
    }
  }
}

extension Memo {
  /// The first line of the answer, as plain words: no heading, list or emphasis marks. nil without a reply.
  var answerLine: String? {
    guard let replyText else { return nil }
    var inFence = false
    for raw in replyText.split(whereSeparator: \.isNewline) {
      let trimmed = raw.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") {
        inFence.toggle()
        continue
      }
      guard !inFence else { continue }
      let line = Self.plainLine(trimmed)
      if !line.isEmpty { return line }
    }
    return nil
  }

  private static let leadingMarks = CharacterSet(charactersIn: "#>*-+ \t")

  private static func plainLine(_ line: String) -> String {
    var text = line.trimmingCharacters(in: leadingMarks)
    for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
    return text.trimmingCharacters(in: .whitespaces)
  }

  /// The grey line of a chat row: what went wrong, else a call's kind and length (its headline is its title), else the last answer's
  /// first line, else the summary's.
  var chatSecondary: String? {
    if state == .failed { return rowSecondary }
    if isCall {
      let length = audioSeconds.map(DurationText.string(seconds:))
      return [kindLabel, length].compactMap { $0 }.joined(separator: " · ")
    }
    return answerLine ?? rowSecondary
  }

  /// "Chat" or "Transcript": the kind a search hit says it is.
  var historyKindName: String {
    mode == .transcribe
      ? String(localized: "Transcript", comment: "Kind label of a transcript-only memo")
      : String(localized: "Chat", comment: "Kind a search hit in History says it is")
  }
}

/// The steps the UI shows, in order: the timeline's handler steps (`ingest` is the upload, not a step of work).
nonisolated enum PipelineSteps {
  static let shown: [MemoStep] = [.transcribe, .act, .notify]

  /// The steps a memo of `mode` goes through: a transcript-only memo skips act.
  static func shown(for mode: MemoMode) -> [MemoStep] {
    mode == .transcribe ? [.transcribe, .notify] : shown
  }

  /// The steps an old memo went through (route and summarize rows exist only on memos from before Hermes decides).
  static func legacy(for memo: Memo) -> [MemoStep] {
    let steps: [MemoStep] =
      memo.mode == .transcribe ? [.transcribe, .notify] : [.transcribe, .route, .act, .summarize, .notify]
    return memo.isTyped ? steps.filter { $0 != .transcribe } : steps
  }

  /// The steps `memo` goes through: a typed memo has no recording, so it skips transcribe.
  static func applicable(to memo: Memo) -> [MemoStep] {
    let steps = shown(for: memo.mode)
    return memo.isTyped ? steps.filter { $0 != .transcribe } : steps
  }

  /// The steps a retry of a failed memo can restart from, in order, the last one being where a plain retry starts. It is the
  /// server's rule (`canRetryFrom` in `server/src/memo/memo.ts`): every step of the memo's pipeline up to the one that failed, where
  /// a step no pipeline has any more (`route`) counts as the next one; and `transcribe` never for a typed memo, which has no recording.
  static func retryable(for memo: Memo) -> [MemoStep] {
    guard memo.state == .failed, let failed = memo.failedStep else { return [] }
    let pipeline: [MemoStep] =
      memo.mode == .transcribe
      ? [.ingest, .transcribe, .summarize, .notify] : [.ingest, .transcribe, .act, .summarize, .notify]
    let reached = MemoStep.allCases.drop { $0 != failed }
    guard let last = pipeline.firstIndex(where: reached.contains) else { return [] }
    return pipeline[...last].filter { $0 != .ingest && !(memo.isTyped && $0 == .transcribe) }
  }

  /// As ``retryable(for:)-(Memo)``, and for a finished memo whose optional summarize step failed, or ended without its summary
  /// landing (a restart cut it), that step alone: the server refuses any other retry on it.
  static func retryable(for detail: MemoDetail) -> [MemoStep] {
    if detail.memo.isSkippedOptionalStep(.summarize),
      detail.steps.contains(where: { $0.step == .summarize && $0.status != .running })
    {
      return [.summarize]
    }
    return retryable(for: detail.memo)
  }

  /// The step the Retry on the row of `step` restarts from: the failed step's, or the next one for a step no pipeline has any
  /// more. `nil` for a row without a Retry.
  static func retryStep(onRowOf step: MemoStep, in detail: MemoDetail) -> MemoStep? {
    let target = retryable(for: detail).last
    let failed = detail.memo.state == .failed ? detail.memo.failedStep : target
    return step == failed ? target : nil
  }
}

extension MemoStep {
  var title: String {
    switch self {
    case .ingest: String(localized: "Upload", comment: "Pipeline step")
    case .transcribe: String(localized: "Transcribe", comment: "Pipeline step")
    case .route: String(localized: "Route", comment: "Pipeline step")
    case .act: String(localized: "Act", comment: "Pipeline step")
    case .summarize: String(localized: "Summarize", comment: "Pipeline step")
    case .notify: String(localized: "Notify", comment: "Pipeline step")
    }
  }
}

extension MemoState {
  var label: String {
    switch self {
    case .receiving: String(localized: "Receiving", comment: "Memo state")
    case .received: String(localized: "Received", comment: "Memo state")
    case .transcribed: String(localized: "Transcribed", comment: "Memo state")
    case .routed: String(localized: "Routed", comment: "Memo state")
    case .needsRoute: String(localized: "Not delivered", comment: "Memo state of an old memo that was never routed")
    case .acted: String(localized: "Acted", comment: "Memo state")
    case .summarized: String(localized: "Summarized", comment: "Memo state")
    case .notified: String(localized: "Done", comment: "Memo state")
    case .failed: String(localized: "Failed", comment: "Memo state")
    }
  }

  var color: Color {
    switch self {
    case .notified: Theme.Status.good
    case .failed: Theme.Status.bad
    default: Theme.Status.neutral
    }
  }
}

/// "38 s", "2 min 12 s", "41 min", "1 h 5 min": the audio lengths on History.
enum DurationText {
  static func string(seconds: Double) -> String {
    let total = Int(seconds.rounded())
    if total < 60 { return "\(total) s" }
    let minutes = total / 60
    if minutes < 60 {
      let rest = total % 60
      return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
    let rest = minutes % 60
    return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
  }
}

// MARK: Transcript document

/// One stretch of a transcript's page: the words of one or more parts as one selectable text, between what cannot go into it.
struct TranscriptRun: Identifiable, Equatable {
  /// The part whose pictures stand above the text.
  var pictured: Memo?
  /// The parts whose words the text holds, oldest first.
  var parts: [Memo] = []
  /// The part whose error or pending line stands below the text.
  var below: Memo?

  var id: String { parts.first?.id ?? below?.id ?? "" }

  /// Consecutive parts share one text, so a selection runs across them; pictures above a part's words and an error or pending
  /// line below them end it. `openID` is the opened memo, whose error the header has. Without `lines` (the Mac's pane draws
  /// no pictures and no lines) every part with words is one text.
  static func runs(of parts: [Memo], openID: String, lines: Bool = true) -> [TranscriptRun] {
    var runs: [TranscriptRun] = []
    var run = TranscriptRun()
    func close() {
      if !run.parts.isEmpty || run.below != nil { runs.append(run) }
      run = TranscriptRun()
    }
    for part in parts {
      if part.plainTranscript != nil {
        if lines, !part.images.isEmpty {
          close()
          run.pictured = part
        }
        run.parts.append(part)
      }
      let hasLine = part.state == .failed ? part.id != openID && part.error != nil : !part.state.isResultReady
      if lines, hasLine {
        run.below = part
        close()
      }
    }
    close()
    return runs
  }

  /// Each part's time as a caption (`captioned`), then its paragraphs.
  func blocks(captioned: Bool) -> [DocumentBlock] {
    parts.flatMap { part in
      let paragraphs = (part.plainTranscript ?? "").split(separator: /\n[ \t\r]*\n/)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .map { DocumentBlock(.body, verbatim: $0) }
      return (captioned ? [DocumentBlock(.caption, verbatim: part.timeText)] : []) + paragraphs
    }
  }
}

// MARK: Plain text

/// What Copy puts on the pasteboard: text with no markup and no style, the same words the screen shows.
extension Memo {
  /// The transcript as spoken, trimmed; nil when there is none.
  var plainTranscript: String? {
    transcript.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The reply (Hermes's markdown) as plain text: emphasis, code marks, heading marks and fences are gone, list items
  /// keep their bullet or number, a link keeps its address in brackets, table cells are tab-separated.
  var plainReply: String? {
    replyText.map(PlainMarkdown.text(from:)).flatMap { $0.isEmpty ? nil : $0 }
  }
}

/// Markdown to plain text through Foundation's block-aware parse: blocks are separated by a blank line (list items and
/// table rows by a single line break), everything else is the characters the reader sees.
nonisolated enum PlainMarkdown {
  static func text(from markdown: String) -> String {
    guard let parsed = ReplyMarkdown.parse(markdown, syntax: .full) else { return trimmed(markdown) }
    var output = ""
    var previous: Block?
    var link: (url: String, label: String)?
    // A link's address follows the whole linked text, once, however many styled runs the label has.
    func closeLink() {
      if let link, link.url != link.label { output += " (\(link.url))" }
      link = nil
    }
    for run in parsed.runs {
      let block = Block(run.presentationIntent?.components ?? [])
      if block != previous {
        closeLink()
        while output.hasSuffix("\n") { output.removeLast() }  // a code block carries its own last line break
        output += block.separator(after: previous)
        output += block.marker
        previous = block
      }
      let piece = String(parsed[run.range].characters)
      if run.link?.absoluteString != link?.url {
        closeLink()
        if let url = run.link?.absoluteString { link = (url, "") }
      }
      link?.label += piece
      output += piece
    }
    closeLink()
    return trimmed(output)
  }

  /// Without the blank lines before the text and the whitespace after it; the first line keeps its indentation (a reply
  /// that opens with an indented code block).
  private static func trimmed(_ text: String) -> String {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
    var result = lines.joined(separator: "\n")
    while let last = result.last, last.isWhitespace { result.removeLast() }
    return result
  }

  /// The block a run sits in: the identities of its enclosing blocks tell two blocks apart; the rest is what the
  /// separator and the list marker need.
  private struct Block: Equatable {
    let identities: [Int]
    let rowIdentity: Int?
    /// The cell's column: empty cells emit no run, so the gap between two columns is what says how many tabs to write.
    let column: Int?
    let listOrdinal: Int?
    let isOrdered: Bool

    init(_ components: [PresentationIntent.IntentType]) {
      identities = components.map(\.identity)
      var row: Int?
      var cell: Int?
      var ordinal: Int?
      var ordered: Bool?
      // Innermost first: the nearest list item and list decide the marker of a nested item.
      for component in components {
        switch component.kind {
        case .tableRow, .tableHeaderRow: row = component.identity
        case .tableCell(let columnIndex): cell = columnIndex
        case .listItem(let value): ordinal = ordinal ?? value
        case .orderedList: ordered = ordered ?? true
        case .unorderedList: ordered = ordered ?? false
        default: break
        }
      }
      rowIdentity = row
      column = cell
      listOrdinal = ordinal
      isOrdered = ordered ?? false
    }

    var isCell: Bool { column != nil }

    /// One tab per column between the cells of a row (an empty cell has no run, so two tabs mark it), a line break
    /// between rows and between list items, a blank line otherwise (so a list or a table starts after a blank line).
    /// Leading empty cells of a row show as leading tabs.
    func separator(after previous: Block?) -> String {
      let leading = String(repeating: "\t", count: column ?? 0)
      guard let previous else { return leading }
      if let column, let before = previous.column, let rowIdentity, rowIdentity == previous.rowIdentity {
        return String(repeating: "\t", count: max(column - before, 1))
      }
      if isCell && previous.isCell { return "\n" + leading }
      if listOrdinal != nil && previous.listOrdinal != nil { return "\n" }
      return "\n\n" + leading
    }

    var marker: String {
      guard let listOrdinal else { return "" }
      return isOrdered ? "\(listOrdinal). " : "- "
    }
  }
}
