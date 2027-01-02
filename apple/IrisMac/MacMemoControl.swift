import Foundation
import IrisUI

/// Every control the Mac offers on a memo, in the detail toolbar and in the row's context menu, with the tooltip that says what it
/// is (`title`), what it does and what it acts on (`help`, one sentence), the menu command that does the same
/// (`command`) and its key (`shortcut`). One table, so a control cannot ship without its tooltip: the toolbar and the row's buttons read `tip` (`MacTooltip`), a context-menu entry reads
/// `help` as the system tooltip, and a test walks `allCases`.
enum MacMemoControl: CaseIterable {
  case readReply, stopReply, readSummary, readFull
  case playRecording, stopRecording
  case continueRecording
  case call
  case copyMenu, copyTranscript, copyReply, copyTranscriptNow, copyReplyNow, copyTranscriptSection, copyTranscriptRow
  case retryMenu, details
  case favorite, unfavorite, archive, unarchive, delete
  case done, notDone

  var help: String {
    switch self {
    case .readReply:
      String(
        localized: "Read the reply aloud: the summary or the whole reply",
        comment: "Tooltip of the speaker menu: its entries read the summary or the whole reply")
    case .stopReply:
      String(localized: "Stop reading the reply", comment: "Tooltip of the speaker button while the reply speaks")
    case .readSummary:
      String(
        localized: "Read the short summary of the reply aloud", comment: "Tooltip of the speaker menu's summary entry")
    case .readFull:
      String(localized: "Read the whole reply aloud", comment: "Tooltip of the speaker menu's full-reply entry")
    case .playRecording:
      String(localized: "Play your recording", comment: "Tooltip: plays what the user said, not the reply")
    case .stopRecording:
      String(localized: "Stop your recording", comment: "Tooltip: stops the user's recording")
    case .continueRecording:
      String(
        localized: "Record more and add it to this transcript", comment: "Tooltip of the toolbar's Continue recording")
    case .call:
      String(localized: "Call Hermes and talk about this conversation", comment: "Tooltip of the toolbar's Call Hermes")
    case .copyMenu:
      String(localized: "Copy the transcript or the reply", comment: "Tooltip of the toolbar's Copy menu")
    case .copyTranscript:
      String(localized: "Copy the transcript as plain text", comment: "Tooltip of the Copy menu's transcript entry")
    case .copyReply:
      String(localized: "Copy the reply as plain text", comment: "Tooltip of the Copy menu's reply entry")
    case .copyTranscriptNow:
      String(
        localized: "Copy the transcript to the clipboard", comment: "Tooltip of the toolbar's Copy of a transcript")
    case .copyReplyNow:
      String(localized: "Copy the reply to the clipboard", comment: "Tooltip of the toolbar's Copy of a reply")
    case .copyTranscriptSection:
      String(
        localized: "Copy the whole transcript", comment: "Tooltip of the Copy button at the transcript's label")
    case .copyTranscriptRow:
      String(
        localized: "Copy this transcript without opening it", comment: "Tooltip of the Copy button on a transcript row")
    case .retryMenu:
      String(localized: "Retry the memo from one of its failed steps", comment: "Tooltip of the Retry menu")
    case .details:
      String(localized: "Show the steps, costs and ids of this answer", comment: "Tooltip of the Details button")
    case .favorite:
      String(localized: "Add this memo to your favorites", comment: "Tooltip of Favorite")
    case .unfavorite:
      String(localized: "Remove this memo from your favorites", comment: "Tooltip of Unfavorite")
    case .archive:
      String(localized: "Move this memo to the archive", comment: "Tooltip of Archive")
    case .unarchive:
      String(localized: "Move this memo back out of the archive", comment: "Tooltip of Unarchive")
    case .delete:
      String(localized: "Delete this memo (you can undo it for a few seconds)", comment: "Tooltip of Delete")
    case .done:
      String(localized: "Mark this memo as done", comment: "Tooltip of Done")
    case .notDone:
      String(localized: "Mark this memo as not done", comment: "Tooltip of Not done")
    }
  }

  /// The tooltip's first line: the control's name, short enough for one line.
  var title: String {
    switch self {
    case .readReply, .readSummary, .readFull:
      String(localized: "Read reply aloud", comment: "Tooltip title of the speaker menu")
    case .stopReply:
      String(localized: "Stop reply", comment: "Tooltip title of the speaker button while the reply speaks")
    case .playRecording:
      String(localized: "Play recording", comment: "Tooltip title: plays what the user said")
    case .stopRecording:
      String(localized: "Stop recording", comment: "Tooltip title: stops the user's recording")
    case .continueRecording:
      String(localized: "Continue recording", comment: "Tooltip title of the toolbar's Continue recording")
    case .call:
      String(localized: "Call Hermes", comment: "Tooltip title of the toolbar's Call Hermes")
    case .copyMenu:
      String(localized: "Copy", comment: "Tooltip title of the toolbar's Copy menu")
    case .copyTranscript, .copyTranscriptNow, .copyTranscriptSection, .copyTranscriptRow:
      String(localized: "Copy transcript", comment: "Tooltip title of a Copy of the transcript")
    case .copyReply, .copyReplyNow:
      String(localized: "Copy reply", comment: "Tooltip title of a Copy of the reply")
    case .retryMenu:
      String(localized: "Retry", comment: "Tooltip title of the Retry menu")
    case .details:
      String(localized: "Details", comment: "Tooltip title of the Details button")
    case .favorite:
      String(localized: "Favorite", comment: "Tooltip title of Favorite")
    case .unfavorite:
      String(localized: "Unfavorite", comment: "Tooltip title of Unfavorite")
    case .archive:
      String(localized: "Archive", comment: "Tooltip title of Archive")
    case .unarchive:
      String(localized: "Unarchive", comment: "Tooltip title of Unarchive")
    case .delete:
      String(localized: "Delete", comment: "Tooltip title of Delete")
    case .done:
      String(localized: "Done", comment: "Tooltip title of Done")
    case .notDone:
      String(localized: "Not done", comment: "Tooltip title of Not done")
    }
  }

  /// The Chat menu's entry that does the same. Stop, undo and copy variants share the entry of their pair.
  var command: MacCommand {
    switch self {
    case .readReply, .stopReply, .readSummary, .readFull: .playReply
    case .playRecording, .stopRecording: .playRecording
    case .continueRecording: .continueRecording
    case .call: .callInChat
    case .copyMenu, .copyTranscript, .copyTranscriptNow, .copyTranscriptSection, .copyTranscriptRow: .copyTranscript
    case .copyReply, .copyReplyNow: .copyReply
    case .retryMenu: .retry
    case .details: .details
    case .favorite, .unfavorite: .favorite
    case .archive, .unarchive: .archive
    case .delete: .delete
    case .done, .notDone: .done
    }
  }

  /// The key that does the same, as the menu writes it.
  var shortcut: String? { command.key?.symbol }

  /// The rich tooltip; `disabledBecause` says why the control cannot be used right now.
  func tip(disabledBecause: String? = nil) -> MacTooltip {
    MacTooltip(title, help, shortcut: shortcut, disabledBecause: disabledBecause)
  }

  /// The tooltip of a Retry of one failed step: it names the step.
  static func retryTip(from step: String, disabledBecause: String? = nil) -> MacTooltip {
    MacTooltip(retryMenu.title, retry(from: step), disabledBecause: disabledBecause)
  }

  /// Why Retry is off while one runs.
  static var retryRunning: String {
    String(localized: "A retry is already running.", comment: "Tooltip of Retry while a retry runs")
  }

  /// Why Call Hermes is off during a call.
  static var callRunning: String {
    String(localized: "A call is already running.", comment: "Tooltip of Call Hermes while a call runs")
  }

  /// Why Delete is off while the memo is being deleted.
  static var deleteRunning: String {
    String(localized: "This memo is already being deleted.", comment: "Tooltip of Delete while the delete runs")
  }

  /// Retry of a single failed step names the step.
  static func retry(from step: String) -> String {
    String(localized: "Retry from \(step)", comment: "Button on the step a memo failed at")
  }
}
