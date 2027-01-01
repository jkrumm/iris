import CoreTransferable
import IrisCore
import UniformTypeIdentifiers

extension UTType {
  /// A chat of this app's own list (declared in `project.yml`).
  nonisolated static let irisMemo = UTType(exportedAs: "com.jkrumm.iris.memo")
}

/// What a dragged row of the list carries: inside this process the chat itself, for every other app its words. The words are the row's
/// own copy of the memo, so a drag never waits for the server (a long transcript in parts gives its newest part).
nonisolated struct MacMemoDrag: Codable, Equatable, Transferable {
  let rowID: String
  let headline: String
  /// The reply, or the transcript of a transcript memo and of one that is still running.
  let text: String

  @MainActor init(_ memo: Memo) {
    rowID = memo.rowID
    headline = memo.listHeadline
    let spoken = memo.mode == .transcribe || memo.macIsRunning
    text = (spoken ? memo.plainTranscript : memo.plainReply ?? memo.plainTranscript) ?? ""
  }

  /// The headline, an empty line, then the text.
  var plainText: String { [headline, text].filter { !$0.isEmpty }.joined(separator: "\n\n") }

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .irisMemo).visibility(.ownProcess)
    ProxyRepresentation(exporting: \.plainText)
  }
}
