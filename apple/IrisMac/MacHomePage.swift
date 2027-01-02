import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// The popover's home, top to bottom: the status line with the gear, the Transcribe and Hermes pair, the most urgent
/// question, the newest memos and one quiet row of commands.
struct MacHomePage: View {
  let root: MacCompositionRoot
  /// What is chosen each time the popover opens: nothing, except in pictures and tests.
  let initialSelection: MacPanelSelection
  let quit: @MainActor () -> Void
  @State private var selection: MacPanelSelection
  /// The mockup shows four rows; the newest five fit a popover.
  private static let recentCount = 5
  /// The symbol of the Hermes button.
  private static let hermesSymbol = "sparkles"

  init(
    root: MacCompositionRoot, initialSelection: MacPanelSelection = MacPanelSelection(),
    quit: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
  ) {
    self.root = root
    self.initialSelection = initialSelection
    self.quit = quit
    _selection = State(initialValue: initialSelection)
  }

  var body: some View {
    let content = content
    VStack(alignment: .leading, spacing: Theme.Spacing.menuGap) {
      MacPanelHeader(
        verdict: MacPanelVerdict(
          isRecording: content.isRecording, hasQuestion: content.askID != nil, unreadChats: root.history.unreadChats),
        updater: root.updater, options: content.options, selection: selection, perform: perform)
      controls
      if root.isConfigured { MacMenuAskCard(root: root, chosen: selection.chosen) }
      MacOutboxStrip(model: root.outbox)
      recent
      status
      MacMenuDivider()
      foot
    }
    .padding(Theme.Spacing.menuInset)
    .background { hiddenKeys }
    .background {
      MacPanelKeys(press: press, opened: { selection = initialSelection })
    }
    .onChange(of: content.items) { _, items in selection.keep(items) }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("mac.home")
  }

  private var recentMemos: [Memo] { Array(root.history.listedMemos.prefix(Self.recentCount)) }

  private var content: MacPanelContent {
    let card = root.isConfigured ? MacMenuAskCard.card(of: root) : nil
    let lists = root.isConfigured && !root.isKeychainUnreadable
    var confirming = false
    if case .confirming = card?.phase { confirming = true }
    return MacPanelContent(
      isGearOpen: selection.isGearOpen, hasUpdater: root.updater != nil, isRecording: root.recording.isRecording,
      offersCall: offersCall, needsSetUp: !root.isConfigured && !root.isKeychainUnreadable,
      isOffline: lists && root.history.offlineSince != nil, askID: card?.ask.id,
      answers: card?.ask.options.map(\.id) ?? [], isConfirming: confirming,
      memoIDs: lists ? recentMemos.map(\.rowID) : [])
  }

  private func press(_ key: MacPanelKey, in window: NSWindow) -> Bool {
    switch key {
    case .previous: selection.move(-1, over: content.items)
    case .next: selection.move(1, over: content.items)
    case .choose:
      guard let chosen = selection.chosen else { return false }
      perform(chosen)
    case .escape:
      if !selection.escape() { MacMenuPopover.dismiss(window) }
    }
    return true
  }

  private func perform(_ item: MacPanelItem) {
    switch item {
    case .gear: selection.toggleGear()
    case .settings:
      selection.closeGear()
      root.showSettings()
    case .update: root.updater?.checkForUpdates()
    case .quit: quit()
    case .stop, .hermes: root.recording.toggle(mode: .hermes)
    case .transcribe: root.recording.toggle(mode: .transcribe)
    case .call: root.toggleCall()
    case .setUp: root.showOnboarding()
    case .retry: Task { await root.history.load() }
    case .answer(let ask, let option): MacMenuAskCard.answer(option, to: ask, of: root)
    case .cancelAnswer: MacMenuAskCard.card(of: root)?.cancelConfirmation()
    case .openAgents: root.showAgents()
    case .memo(let id): root.show(id)
    case .ask: root.askFromMenu(closing: NSApp.keyWindow)
    case .newMemo: root.newMemo()
    case .openMain: root.showMainWindow()
    }
  }

  /// The keys whose lines are out of sight: Settings and Quit behind the gear, Refresh while the connection is live.
  private var hiddenKeys: some View {
    Group {
      Button(String(localized: "Settings…", comment: "Menu line: opens the settings window")) { perform(.settings) }
        .keyboardShortcut(",")
      Button(String(localized: "Quit Iris", comment: "Quits the menu-bar app")) { perform(.quit) }
        .keyboardShortcut("q")
      Button(String(localized: "Refresh", comment: "The refresh button")) { Task { await root.refresh() } }
        .keyboardShortcut(MacCommand.refresh.key?.shortcut)
    }
    .opacity(0)
    .frame(width: 0, height: 0)
    .accessibilityHidden(true)
  }

  /// The connection line (only while not connected) and, while the live connection is down, how old the list is and the
  /// refresh button.
  private var status: some View {
    HStack(spacing: 0) {
      MacConnectionLine(root: root)
      Spacer(minLength: 0)
      if root.history.feed.downSince != nil {
        MacRefreshControl(root: root, bindsKey: false)
          .buttonStyle(.plain)
          .foregroundStyle(Theme.Ink.muted)
          .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
      }
    }
  }

  private var foot: some View {
    HStack(spacing: 0) {
      MacPanelCommand(
        title: String(localized: "Ask Iris…", comment: "Menu line: opens the ask panel"), id: "mac.menu.ask",
        help: String(
          localized: "Opens a panel for a typed question over any app.",
          comment: "Tooltip of the popover's Ask Iris line and the note under the ask key in Settings"),
        key: root.askKeyDescription ?? "", chosen: selection.chosen == .ask
      ) { perform(.ask) }
      Spacer(minLength: 0)
      MacPanelCommand(
        title: String(localized: "New memo…", comment: "Menu line: opens the main window on the New memo page"),
        id: "mac.menu.new",
        help: String(
          localized: "Open the New memo page in the main window", comment: "Tooltip of the popover's New memo line"),
        key: "⌘N", chosen: selection.chosen == .newMemo  // l10n:ignore key hint
      ) { perform(.newMemo) }
      .keyboardShortcut("n")
      Spacer(minLength: 0)
      MacPanelCommand(
        title: String(localized: "Open Iris", comment: "Menu line: opens the main window"), id: "mac.menu.open",
        help: String(localized: "Show the main window", comment: "Tooltip of the popover's Open Iris line"),
        key: "⌘O", chosen: selection.chosen == .openMain  // l10n:ignore key hint
      ) { perform(.openMain) }
      .keyboardShortcut("o")
    }
  }

  private var offersCall: Bool { root.call.isOffered || root.call.isActive }

  /// The takes, and beside them the phone while the server takes calls.
  private var controls: some View {
    HStack(spacing: Theme.Spacing.sm) {
      takeButtons
      if offersCall { callButton }
    }
  }

  /// Starts a new call; ends the running one.
  private var callButton: some View {
    let isActive = root.call.isActive
    let title =
      isActive
      ? String(localized: "End call", comment: "Menu bar: hangs up the running call")
      : String(localized: "Call Hermes", comment: "Menu bar: starts a call")
    let color = isActive ? Theme.Status.bad : Theme.Accent.tint
    return Button {
      perform(.call)
    } label: {
      Image(systemName: isActive ? "phone.down.fill" : "phone.fill")
        .accessibilityHidden(true)
        .themeFont(.footnote, weight: .semibold)
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Spacing.menuButtonHorizontal)
        .padding(.vertical, Theme.Spacing.menuButtonVertical)
        .background(color.opacity(0.18), in: .capsule)
        .modifier(ChosenRing(chosen: selection.chosen == .call))
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .macTooltip(
      MacTooltip(
        title,
        isActive
          ? String(localized: "Hang up", comment: "Tooltip of End call on the call panel")
          : String(localized: "Start a new call with Hermes", comment: "Tooltip of the popover's phone button"),
        shortcut: MacCommand.callHermes.key?.symbol)
    )
    .accessibilityLabel(title)
    .accessibilityIdentifier("mac.menu.call")
  }

  /// Hermes (primary, with the global key's shortcut) and Transcribe start a take in their mode; while a take runs one Stop
  /// button ends it, whichever mode it is in.
  @ViewBuilder private var takeButtons: some View {
    if root.recording.isRecording {
      Button {
        perform(.stop)
      } label: {
        HStack(spacing: Theme.Spacing.xs) {
          Image(systemName: "stop.fill").accessibilityHidden(true)
          Text(String(localized: "Stop", comment: "Stops the take"))
        }
        .modifier(TakeButtonStyle(prominent: true, chosen: selection.chosen == .stop))
      }
      .buttonStyle(.plain)
      .macTooltip(
        MacTooltip(
          String(localized: "Stop", comment: "Stops the take"),
          String(
            localized: "Stop the running take and send it", comment: "Tooltip of the popover's Stop while a take runs"),
          shortcut: root.hotkey.shortcutDescription)
      )
      .accessibilityIdentifier("mac.record")
    } else {
      HStack(spacing: Theme.Spacing.sm) {
        Button {
          perform(.transcribe)
        } label: {
          HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "text.alignleft").accessibilityHidden(true)
            Text(String(localized: "Transcribe", comment: "Starts a transcript-only take from the menu-bar panel"))
          }
          .modifier(TakeButtonStyle(prominent: false, chosen: selection.chosen == .transcribe))
        }
        .buttonStyle(.plain)
        .macTooltip(
          MacTooltip(
            String(localized: "Transcribe", comment: "Starts a transcript-only take from the menu-bar panel"),
            String(
              localized: "Start a take and get its transcript only", comment: "Tooltip of the popover's Transcribe"))
        )
        .accessibilityIdentifier("mac.record.transcribe")
        Button {
          perform(.hermes)
        } label: {
          HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: Self.hermesSymbol).accessibilityHidden(true)
            Text(String(localized: "Hermes", comment: "Starts a take Hermes acts on, from the menu-bar panel"))
            if let shortcut = root.hotkey.shortcutDescription {
              Text(verbatim: shortcut).fontWeight(.medium).opacity(0.7)
            }
          }
          .modifier(TakeButtonStyle(prominent: true, chosen: selection.chosen == .hermes))
        }
        .buttonStyle(.plain)
        .macTooltip(
          MacTooltip(
            String(localized: "Hermes", comment: "Starts a take Hermes acts on, from the menu-bar panel"),
            hermesSentence,
            shortcut: root.hotkey.shortcutDescription)
        )
        .accessibilityIdentifier("mac.record")
      }
    }
  }

  /// What the Hermes button starts, and the model the take runs on when the server offers a choice.
  private var hermesSentence: String {
    guard let preset = root.recording.shownPreset else {
      return String(
        localized: "Start a take that Hermes acts on", comment: "Tooltip of the popover's Hermes take button")
    }
    return String(
      localized: "Start a take that Hermes acts on (model: \(preset.label))",
      comment: "Tooltip of the popover's Hermes take button; the argument is the model's name")
  }

  @ViewBuilder private var recent: some View {
    if root.isKeychainUnreadable {
      MacKeychainNotice(root: root)
        .padding(Theme.Spacing.menuInset)
    } else if !root.isConfigured {
      VStack(spacing: Theme.Spacing.sm) {
        Text("Add your server URL and device token to see your memos.", comment: "History prompt without a connection")
          .themeFont(.footnote)
          .foregroundStyle(Theme.Ink.muted)
          .multilineTextAlignment(.center)
        Button(String(localized: "Set Up Iris", comment: "Opens the onboarding window")) { perform(.setUp) }
          .buttonStyle(.borderedProminent)
          .modifier(ChosenRing(chosen: selection.chosen == .setUp))
          .macTooltip(
            MacTooltip(
              String(localized: "Set Up Iris", comment: "Opens the onboarding window"),
              String(
                localized: "Open the setup window to connect Iris to the server", comment: "Tooltip of Set Up Iris"))
          )
          .accessibilityIdentifier("mac.menu.connect")
      }
      .frame(maxWidth: .infinity)
      .padding(Theme.Spacing.menuInset)
    } else {
      let memos = recentMemos
      if let since = root.history.offlineSince {
        HistoryNotice(text: HistoryModel.offlineText(since: since)) { perform(.retry) }
          .accessibilityIdentifier("mac.menu.offline")
          .modifier(ChosenRing(chosen: selection.chosen == .retry))
          .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
          .padding(.vertical, Theme.Spacing.menuLineVertical)
      }
      if memos.isEmpty, root.history.listState == .loading {
        HistoryPlaceholderRows().padding(.horizontal, Theme.Spacing.menuRowHorizontal)
      } else if memos.isEmpty {
        Text(
          root.history.loadFailed
            ? String(localized: "Could not load memos", comment: "History error title")
            : String(localized: "No memos", comment: "History empty title")
        )
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.faint)
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.menuInset)
      }
      ForEach(memos) { memo in
        MacMemoRow(root: root, model: root.history, memo: memo, chosen: selection.chosen == .memo(memo.rowID))
      }
    }
  }
}

/// A line of the gear's options (`.menu .ln`): the title, its shortcut hint right in faint text, a hover highlight.
struct MacMenuLine: View {
  let title: String
  let id: String
  let help: String
  let hint: String
  /// The keyboard is on this line.
  var chosen = false
  /// The hint is a notice (an update is waiting), not a key: it shows in the accent colour.
  var emphasized = false
  /// Set while the line cannot be used: the tooltip says why.
  var disabledBecause: String?
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack {
        Text(verbatim: title).themeFont(.footnote).foregroundStyle(Theme.Ink.primary)
        Spacer()
        Text(verbatim: hint).themeFont(.caption).foregroundStyle(emphasized ? Theme.Accent.tint : Theme.Ink.faint)
      }
      .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
      .padding(.vertical, Theme.Spacing.menuLineVertical)
      .background(
        hovering || chosen ? Theme.Surface.subtle : .clear, in: .rect(cornerRadius: Theme.Spacing.menuLineRadius)
      )
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .macTooltip(
      MacTooltip(title, help, shortcut: emphasized || hint.isEmpty ? nil : hint, disabledBecause: disabledBecause)
    )
    .onHover { hovering = $0 }
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier(id)
  }
}

/// A command of the foot row: quiet, with its key after it.
private struct MacPanelCommand: View {
  let title: String
  let id: String
  let help: String
  let key: String
  let chosen: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Spacing.xs) {
        Text(verbatim: title).foregroundStyle(Theme.Ink.muted)
        Text(verbatim: key).foregroundStyle(Theme.Ink.faint)
      }
      .themeFont(.caption)
      .lineLimit(1)
      .padding(.horizontal, Theme.Spacing.menuFootHorizontal)
      .padding(.vertical, Theme.Spacing.menuLineVertical)
      .background(
        hovering || chosen ? Theme.Surface.subtle : .clear, in: .rect(cornerRadius: Theme.Spacing.menuLineRadius)
      )
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .macTooltip(MacTooltip(title, help, shortcut: key.isEmpty ? nil : key))
    .onHover { hovering = $0 }
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier(id)
  }
}

/// The keyboard's mark on a button that draws its own face.
private struct ChosenRing: ViewModifier {
  let chosen: Bool

  func body(content: Content) -> some View {
    content.overlay {
      if chosen { Capsule().strokeBorder(Theme.Accent.tint, lineWidth: 1.5) }
    }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

/// A capsule button face of the take pair, each half the row: the accent one is the primary take, the muted one the
/// secondary.
private struct TakeButtonStyle: ViewModifier {
  let prominent: Bool
  let chosen: Bool

  func body(content: Content) -> some View {
    let color = prominent ? Theme.Accent.tint : Theme.Ink.secondary
    content
      .themeFont(.footnote, weight: .semibold)
      .foregroundStyle(color)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, Theme.Spacing.menuButtonHorizontal)
      .padding(.vertical, Theme.Spacing.menuButtonVertical)
      .background(color.opacity(prominent ? 0.18 : 0.12), in: .capsule)
      .modifier(ChosenRing(chosen: chosen))
      .contentShape(.capsule)
  }
}
