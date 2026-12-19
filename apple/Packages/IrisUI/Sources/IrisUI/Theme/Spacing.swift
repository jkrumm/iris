import SwiftUI

/// The one spacing scale. Views never carry a spacing literal: they take a step or a role from here.
///
/// The steps are the 2/4/8-based values the mockups use (`docs/design/mockups/*.css`, `--space-*` plus the
/// literal paddings and gaps of the round-1/2 pages); `xs…xl` are the basalt tokens, the rest fill the gaps
/// between them. The roles name where a step is used, so a value changes in one place.
extension Theme.Spacing {
  // MARK: Steps (pt)
  public static let hair: CGFloat = 2
  public static let tick: CGFloat = 3
  public static let snug: CGFloat = 6
  public static let cozy: CGFloat = 10
  public static let inset: CGFloat = 14
  public static let gutter: CGFloat = 20

  // MARK: Roles
  /// Leading/trailing margin of a screen's content: title, section labels, rows, chip rows.
  public static let screenMargin = gutter
  /// Gap above a section label, and below it before the first row.
  public static let sectionTop = inset
  public static let sectionBottom = snug
  /// A list row: vertical padding, gap between its columns, gap between its lines.
  public static let rowVertical = md
  public static let rowColumnGap = md
  public static let rowLineGap = tick
  /// A transcript row's vertical padding: two tight lines stay under 64 pt at the default text size (Report "Screens, heute und Ziel", picture 1).
  public static let rowVerticalCompact = cozy
  /// Chips: gap between them in a row, padding inside one.
  public static let chipGap = snug
  public static let chipInsetHorizontal = md
  /// Chip height: the quick-filter row, and the larger chips of the filter sheet (`.fc` in `history.html`).
  public static let chipHeight: CGFloat = 30
  public static let chipHeightLarge: CGFloat = 36
  /// A bottom sheet's side and bottom inset (`.fsheet`).
  public static let sheetInset: CGFloat = 18
  /// Floating bars (search, tab dock, record): side inset and gap between neighbours.
  public static let barInset = inset
  public static let barGap = cozy
  /// The drawn height of each of the three record capsules, inside a `tapTarget` hit area (the owner found 52, then 44, too big,
  /// 2026-12-19).
  public static let recordButtonHeight: CGFloat = 36
  /// A floating bar's height and the diameter of its round buttons (`.searchbar`, `.fbtn` in `history.html`).
  public static let barControlSize = tapTarget
  /// The smallest area a control answers taps in (Apple's 44 pt); a smaller visual is padded to it with a content shape.
  public static let tapTarget: CGFloat = 44
  /// A card (`DetailCard`, panels): padding inside it.
  public static let cardInsetHorizontal = inset
  public static let cardInsetVertical = md
}

/// The Mac menu-bar popover (`mac.html`, variant `menu`: `.menu`, `.menu .top`, `.menu .m`, `.menu .ln`, `.menu .st`).
extension Theme.Spacing {
  /// `.menu` width (340) plus room for the German strings; every page of the popover is this wide.
  public static let menuWidth: CGFloat = 360
  /// Height of the History and Settings pages (the home page fits its content).
  public static let menuPageHeight: CGFloat = 520
  /// `.menu` padding and the gap between its children.
  public static let menuInset = md
  public static let menuGap = hair
  /// `.menu .top` padding: 4 above, 10 below, 6 at the sides.
  public static let menuHeaderTop = xs
  public static let menuHeaderBottom = cozy
  public static let menuHeaderSide = snug
  /// `.menu .m`: padding 9 / 10, column gap 10, line gap 1, radius 12.
  public static let menuRowVertical: CGFloat = 9
  public static let menuRowHorizontal = cozy
  public static let menuRowLineGap: CGFloat = 1
  public static let menuRowRadius: CGFloat = 12
  /// `.menu .ln`: padding 7 / 10, radius 8.
  public static let menuLineVertical: CGFloat = 7
  public static let menuLineRadius: CGFloat = 8
  /// `.menu hr`: 6 above and below and at the sides.
  public static let menuDivider = snug
  /// `.menu .st`: padding 6 / 10 / 2.
  public static let menuFooterTop = snug
  public static let menuFooterBottom = hair
  /// The tallest the quick answer grows in the popover before it scrolls (the `menu` variant has no mockup of it yet; about a
  /// third of the popover page).
  public static let menuAnswerMaxHeight: CGFloat = 280
  /// A Mac chip's height (the quick-filter row in the popover's history page).
  public static let menuChipHeight: CGFloat = 26
  /// The Record button's padding (`.btn.sm`).
  public static let menuButtonVertical = snug
  public static let menuButtonHorizontal = cozy
}

/// The Mac recording panel (`mac.html`, variant `panel`: `.panel`, `.panel .btn.stop`, `.panel .tm`, `.panel .wave`, `.panel .chip`, `.panel .btn.x`).
extension Theme.Spacing {
  /// `.panel` is 340 wide in the mockup; 430 here, so the microphone chip names the built-in device in full ("MacBook Pro
  /// Microphone") and cuts a longer one in the middle at `panelMicNameMax`; the level bars take the slack.
  public static let panelWidth: CGFloat = 430
  public static let panelMicNameMax: CGFloat = 170
  /// The cut of the microphone name while the model chip sits beside it: the chip takes about 90 pt of the row.
  public static let panelMicNameMaxWithPreset: CGFloat = 90
  /// `.panel` radius 28: half the one-row height (a capsule); a failure message keeps the same corner.
  public static let panelRadius: CGFloat = 28
  /// `.panel` padding 10 / 10, gap 8 between its children.
  public static let panelVertical = cozy
  public static let panelHorizontal = cozy
  public static let panelGap = sm
  /// `.panel .wave` height.
  public static let panelLevelHeight: CGFloat = 24
  /// `.panel .btn.stop` diameter 34 (round, red); `.panel .btn.x` diameter 30 (cancel).
  public static let panelStopSize: CGFloat = 34
  public static let panelButtonHeight: CGFloat = 30
  /// `.panel .chip` height 30 (microphone icon and chevron).
  public static let panelChipHeight = chipHeight
}

/// The Mac desktop app (main window, Settings, onboarding). Values follow the macOS HIG for lists and forms (a compact row is
/// about 40 pt, a content margin 20 pt, a sidebar 200-240 pt wide) and ntfy-mac's `HistoryWindow` / `SettingsWindow`
/// (220 pt sidebar, 340 pt list, 20 pt detail margins).
extension Theme.Spacing {
  /// The three columns of the main window: sidebar, list and the least the detail may shrink to.
  public static let windowSidebarMin: CGFloat = 190
  public static let windowSidebarIdeal: CGFloat = 220
  public static let windowListMin: CGFloat = 300
  public static let windowListIdeal: CGFloat = 340
  public static let windowDetailMin: CGFloat = 420
  /// The main window's opening size.
  public static let windowWidth: CGFloat = 1100
  public static let windowHeight: CGFloat = 720
  /// A compact list row: vertical padding and the gap between its two lines.
  public static let macRowVertical: CGFloat = 5
  public static let macRowLineGap = hair
  /// The list's smallest row (a headline line, the status line and their padding). The macOS `List` keeps a fixed 24 pt row and
  /// clips the second line unless both the list (`defaultMinListRowHeight`) and the row (`frame(minHeight:)`) carry a minimum.
  public static let macRowMinHeight: CGFloat = 44
  /// The detail pane: margin around the content, gap between its sections, and the readable width of a text column.
  public static let macDetailMargin = lg
  public static let macSectionGap: CGFloat = 20
  public static let macReadableWidth: CGFloat = 680
  /// Section label to its content, and the gap between a header's lines.
  public static let macLabelGap = snug
  public static let macHeaderGap = snug
  /// A transcript's or reply's line spacing (13 pt text, about 1.4 line height).
  public static let macLineSpacing: CGFloat = 3
  /// A bar under the detail's header (the route answer): inset inside it and its corner radius.
  public static let macBarInset = cozy
  public static let macBarRadius: CGFloat = 8
  /// The inline metadata chip: padding and height.
  public static let macChipHorizontal = snug
  public static let macChipVertical = hair
  /// A Settings tab's form width, and the onboarding window (`≈ 480 x 420`).
  public static let macSettingsWidth: CGFloat = 460
  public static let macSettingsHeight: CGFloat = 330
  public static let macOnboardingWidth: CGFloat = 480
  public static let macOnboardingHeight: CGFloat = 350
  /// The What's new window and the release history sheet: a column of notes, as wide as the onboarding window.
  public static let macWhatsNewWidth = macOnboardingWidth
  public static let macWhatsNewHeight: CGFloat = 560
  /// The onboarding window's margin and gap between its blocks.
  public static let macOnboardingInset: CGFloat = 32
  public static let macOnboardingGap: CGFloat = 16
  /// A status dot's diameter next to a route or state.
  public static let macDot: CGFloat = 7
  /// The side of the Copy button that shows on a transcript row while the pointer is over it.
  public static let macRowCopySize: CGFloat = 18
  /// The Agents view (plan exhibit E of Issue 7783): the questions in a column of at most this width, the pins beside it from
  /// `macPinsMin` up to `macPinsMax` wide, and below it when the window cannot hold both.
  public static let macAgentsColumn: CGFloat = 640
  public static let macPinsMin: CGFloat = 300
  public static let macPinsMax: CGFloat = 420
}

/// The agents' cards (an ask and a pin; plan exhibit B of Issue 7783, the Agents tab and the conversation show the same two cards).
extension Theme.Spacing {
  /// An ask's option row: at least this tall, full width, so a thumb finds it (the rows grow with their label and detail).
  public static let optionRowMinHeight: CGFloat = 52
  /// Between two option rows, and between a row and the line that confirms or cancels it.
  public static let optionGap = snug
  /// A card's blocks (header, question, context, attachment, options, own answer, fallback) are this far apart.
  public static let cardGap = cozy
  /// The status dot of a pin's tone.
  public static let toneDot: CGFloat = 8
}

/// Chat bubbles of the memo detail and the thread (iMessage-style: the user right, Iris left). No mockup page draws them; the
/// insets reuse the card steps and the radius is the usual 18 pt message-bubble corner.
extension Theme.Spacing {
  /// Padding inside a bubble: tight, so a thread shows more of the conversation per screen.
  public static let bubbleInsetHorizontal = md
  public static let bubbleInsetVertical = sm
  /// Bubble content to the footer's hairline, and the hairline to the footer (the inline reply player).
  public static let bubbleFooterGap = snug
  /// Between two turns of a conversation, and between an exchange's line and its first turn; the sides and the two surfaces
  /// (tinted right, panel left) tell the speakers apart, not the gap.
  public static let turnGap = sm
  /// The corner radius, and the small one at the corner that points at the speaker.
  public static let bubbleRadius: CGFloat = 18
  public static let bubbleTailRadius = xs
  /// The widest a bubble grows, as a fraction of the row: the user's leaves room on the left, Iris's a little on the right.
  public static let bubbleUserWidthFraction: CGFloat = 0.9
  public static let bubbleAssistantWidthFraction: CGFloat = 0.95
  /// Bubble to the time caption under it, and the caption's inset from the bubble's edge.
  public static let bubbleCaptionGap = hair
  public static let bubbleCaptionInset = snug
}

/// The Mac chat (`mac.html`, variants `chat` and `chat-new`: `.chatwin .scroll`, `.col`, `.turn`, `.composer`, `.composer .field`, `.composer .send`, `.empty`).
extension Theme.Spacing {
  /// `.chatwin .col` gap: between two turns of the conversation (the shared `turnGap`).
  public static let macTurnGap = turnGap
  /// `.chatwin .composer` padding 14 / 24 (the detail margin at the sides), gap 6 between field and buttons.
  public static let macComposerInsetVertical = inset
  public static let macComposerGap = snug
  /// `.chatwin .composer .field`: radius 12, padding 6 / 10.
  public static let macComposerRadius: CGFloat = 12
  public static let macComposerFieldHorizontal = cozy
  public static let macComposerFieldVertical = snug
  /// `.chatwin .composer .send` diameter 28.
  public static let macComposerButtonSize: CGFloat = 28
  /// `.chatwin .empty` gap 10 between the symbol, the title and the line.
  public static let macEmptyGap = cozy
  /// The zoomed diagram's sheet (a diagram is the reading width and about 3:2).
  public static let macSheetWidth: CGFloat = 760
  public static let macSheetHeight: CGFloat = 520
}
