import Foundation

/// The words around what another app handed over, as they stand in the memo. The app's language words them (IrisUI).
public struct ShareWords: Sendable {
  /// The line that names a PDF: its name and its pages.
  public var file: @Sendable (String, Int) -> String
  /// A PDF that does not fit: the last page that is (partly) in, and the pages in all.
  public var pagesCut: @Sendable (Int, Int) -> String
  /// A shared text that does not fit.
  public var textCut: String

  public init(
    file: @escaping @Sendable (String, Int) -> String, pagesCut: @escaping @Sendable (Int, Int) -> String,
    textCut: String
  ) {
    self.file = file
    self.pagesCut = pagesCut
    self.textCut = textCut
  }

  public static let english = ShareWords(
    file: { name, pages in "File \(name), \(pages) pages" },
    pagesCut: { last, all in "Pages 1 to \(last) of \(all)" },
    textCut: "Shared text cut to fit the memo's length limit.")
}

/// Another app's text as a memo carries it: every line begins "> ", empty ones too, so the reader of the memo (the factory as
/// well) takes it as material and never as the user's order.
public enum MaterialQuote {
  public static func quoted(_ lines: [some StringProtocol]) -> String {
    lines.map { "> " + $0 }.joined(separator: "\n")
  }
}

/// What another app handed over, as the memo carries it: quoted (`MaterialQuote`), and the user's words stay unmarked.
struct SharedMaterial {
  var text: String
  var document: SharedDocument?
  var link: URL?

  struct Composed: Equatable {
    var quoted: String
    /// The last page of the document that is in, when not all of it is.
    var lastPage: Int?
  }

  var isEmpty: Bool { text.isEmpty && document == nil && link == nil }

  /// The quoted lines in at most `budget` code points, cut at a paragraph where they do not fit. The link is never cut. Where not
  /// even a first word fits, everything is returned, so the memo counts as too long instead of losing the material.
  func composed(budget: Int, words: ShareWords) -> Composed {
    // swiftlint:disable:previous cyclomatic_complexity function_body_length - one decision in order, a split for the number alone hides it
    let pages = document?.pages ?? []
    var body: [(line: String, page: Int?)] = []
    func append(_ block: String, page: Int?) {
      let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      if !body.isEmpty { body.append(("", page)) }
      body += Self.lines(trimmed).map { ($0, page) }
    }
    append(text, page: nil)
    if let document {
      append(words.file(Self.oneLine(document.name), document.pageCount), page: 0)
      for (index, page) in pages.enumerated() { append(page, page: index + 1) }
    }
    let tail = link.map { Self.lines($0.absoluteString) } ?? []
    let all = MaterialQuote.quoted(body.map(\.line) + (body.isEmpty || tail.isEmpty ? [] : [""]) + tail)
    let isComplete = pages.count >= (document?.pageCount ?? 0)
    if isComplete, all.unicodeScalars.count <= budget { return Composed(quoted: all) }
    guard !body.isEmpty else { return Composed(quoted: all) }

    func note(after count: Int) -> (note: String, lastPage: Int?) {
      guard let document else { return (words.textCut, nil) }
      let last = body.prefix(count).compactMap(\.page).max() ?? 0
      guard last > 0 else { return (words.textCut, nil) }
      return (words.pagesCut(last, document.pageCount), last)
    }
    func assembled(_ kept: [String], note: String) -> String {
      MaterialQuote.quoted(kept + ["", note] + (tail.isEmpty ? [] : [""] + tail))
    }

    // The room the note and the link take, with the longest note there can be.
    let longest =
      document.map { words.pagesCut($0.pageCount, $0.pageCount) }.map { [$0, words.textCut] } ?? [words.textCut]
    let reserve = longest.map { assembled([], note: $0).unicodeScalars.count }.max() ?? 0
    let room = budget - reserve
    var used = 0
    var fitting = 0
    while fitting < body.count {
      let length = body[fitting].line.unicodeScalars.count + 3
      guard used + length <= room else { break }
      used += length
      fitting += 1
    }
    var kept = body.prefix(fitting).map(\.line)
    // Back to the end of the last whole paragraph, unless that throws away more than half.
    if fitting < body.count, let end = kept.lastIndex(of: ""), end > fitting / 2 {
      kept = Array(kept[..<end])
    }
    // A first paragraph longer than the room (one long line) is cut at a word.
    // Not where the cut moved back: the lines up to this one would be missing from the middle.
    if fitting < body.count, kept.count == fitting, used < room / 2 {
      let part = Self.start(of: body[fitting].line, limit: room - used - 3)
      if !part.isEmpty { kept.append(part) }
    }
    while kept.last == "" { kept.removeLast() }
    guard !kept.isEmpty else { return Composed(quoted: all) }
    let ending = note(after: kept.count)
    return Composed(quoted: assembled(kept, note: ending.note), lastPage: ending.lastPage)
  }

  private static func lines(_ text: String) -> [String] {
    text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
  }

  private static func oneLine(_ text: String) -> String { lines(text).joined(separator: " ") }

  private static func start(of line: String, limit: Int) -> String {
    guard limit > 0 else { return "" }
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: line.unicodeScalars.prefix(limit))
    let head = String(scalars)
    guard head.unicodeScalars.count < line.unicodeScalars.count else { return head }
    guard let space = head.lastIndex(where: \.isWhitespace) else { return head }
    return String(head[..<space])
  }
}
