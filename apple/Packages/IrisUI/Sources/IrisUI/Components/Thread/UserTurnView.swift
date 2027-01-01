import SwiftUI

/// What the user said (spoken or typed) as a turn of the conversation: a bubble in the accent tint on the right with the time under
/// it. `onCopy` adds Copy, `shareText` Share… and `onDetails` Details to its long press.
public struct UserTurnView: View {
  private let text: String
  private let time: String
  private let identifier: String
  private let textRole: Theme.TextRole
  private let onCopy: (() -> Void)?
  private let onDetails: (() -> Void)?
  private let shareText: String?
  private let gist: String?
  private let collapsedLineLimit: Int?
  private let startsExpanded: Bool
  private let pictures: MemoPictures?

  /// - Parameters:
  ///   - pictures: The pictures the turn was sent with, above its text.
  ///   - textRole: The size of the text: the iPhone's 15 pt `.subheadline`, the Mac passes `.footnote`.
  ///   - gist: The short gist of a long transcript (the memo's `transcriptGist`); shown in place of the text while it is folded.
  ///   - collapsedLineLimit: Folds a text longer than this many lines to its gist, else to its first lines, behind a Show full
  ///     message button (a long transcript); `nil` shows it whole.
  ///   - startsExpanded: Opens a folded text expanded (previews and snapshots; the reader's own tap does the rest).
  public init(
    text: String, time: String, identifier: String = "thread.turn.user", textRole: Theme.TextRole = .subheadline,
    onCopy: (() -> Void)? = nil, onDetails: (() -> Void)? = nil, gist: String? = nil, collapsedLineLimit: Int? = nil,
    startsExpanded: Bool = false, pictures: MemoPictures? = nil, shareText: String? = nil
  ) {
    self.shareText = shareText
    self.pictures = pictures
    self.text = text
    self.time = time
    self.identifier = identifier
    self.textRole = textRole
    self.onCopy = onCopy
    self.onDetails = onDetails
    self.gist = gist
    self.collapsedLineLimit = collapsedLineLimit
    self.startsExpanded = startsExpanded
  }

  public var body: some View {
    ChatBubble(side: .user, time: time, onCopy: onCopy, onDetails: onDetails, shareText: shareText) {
      VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
        if let pictures { MemoPicturesView(pictures) }
        if let collapsedLineLimit {
          ClampedText(
            text: text, gist: gist, role: textRole, lineLimit: collapsedLineLimit, startsExpanded: startsExpanded)
        } else {
          Text(verbatim: text)
            .irisThemeFont(textRole)
            .foregroundStyle(Theme.Ink.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("You", bundle: #bundle, comment: "Who spoke a turn in a thread"))
    .accessibilityIdentifier(identifier)
  }
}
