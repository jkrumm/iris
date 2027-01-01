import AppKit
import IrisUI
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// The Settings scene (⌘,): a native tabbed window with grouped forms. Connection (server URL, device token, test and save),
/// Recording (the global key) and General (launch at login, quit).
struct MacSettingsView: View {
  @Bindable var root: MacCompositionRoot

  var body: some View {
    TabView(selection: $root.settingsTab) {
      Tab(String(localized: "Connection", comment: "Settings tab"), systemImage: "network", value: .connection) {
        MacConnectionForm(root: root, model: root.connectionForm, tester: root.connectionTest)
      }
      Tab(String(localized: "Recording", comment: "Settings tab"), systemImage: "mic", value: .recording) {
        MacRecordingForm(root: root)
      }
      Tab(String(localized: "General", comment: "Settings tab"), systemImage: "gearshape", value: .general) {
        MacGeneralForm(updater: root.updater, presence: root.presence)
      }
    }
    .frame(width: Theme.Spacing.macSettingsWidth, height: Theme.Spacing.macSettingsHeight)
    .onAppear { root.noteWindow("settings", "open") }
    .onDisappear { root.noteWindow("settings", "close") }
    .accessibilityIdentifier("mac.settings")
  }
}

/// Server URL and device token, saved like on the iPhone (token in the Keychain), with the probe of the typed values.
struct MacConnectionForm: View {
  let root: MacCompositionRoot
  @Bindable var model: ConnectionModel
  let tester: ConnectionTester

  var body: some View {
    Form {
      Section {
        TextField(
          String(localized: "Server URL", comment: "Settings connection field"), text: $model.urlText,
          prompt: Text(verbatim: "https://iris.example.com")
        )
        .textContentType(.URL)
        .autocorrectionDisabled()
        .accessibilityIdentifier("mac.settings.url")
        SecureField(String(localized: "Device token", comment: "Settings connection field"), text: $model.tokenText)
          .autocorrectionDisabled()
          .accessibilityIdentifier("mac.settings.token")
      } footer: {
        if let failure = model.failure {
          Text(verbatim: failure.message)
            .foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("mac.settings.error")
        }
      }
      .macSettingsRow()
      Section {
        // One row: what a test or save since the last edit found, else what the link says (the two would read "Connected" twice).
        if root.isKeychainUnreadable {
          MacKeychainNotice(root: root)
        }
        // While unreadable there is no connection to report; what a test of the typed values found still shows.
        if !root.isKeychainUnreadable || tester.outcome != nil {
          LabeledContent(String(localized: "Status", comment: "Settings: the connection status row")) {
            if tester.outcome != nil {
              MacTestResultLine(outcome: tester.outcome)
            } else {
              status
            }
          }
          .accessibilityIdentifier("mac.settings.status")
        }
      }
      .macSettingsRow()
      Section {
        HStack {
          Spacer()
          Button(String(localized: "Test connection", comment: "Probes the typed server URL and token without saving"))
          {
            tester.test(urlText: model.urlText, tokenText: model.tokenText)
          }
          .disabled(!model.canSave || tester.outcome == .testing)
          .help(
            String(
              localized: "Check the server URL and token without saving them", comment: "Tooltip of Test connection")
          )
          .accessibilityIdentifier("mac.settings.test")
          Button(String(localized: "Save", comment: "Saves the server URL and device token")) {
            model.save()
            guard model.failure == nil else { return }
            tester.test(urlText: model.urlText, tokenText: model.tokenText, saved: true)
          }
          .keyboardShortcut(.defaultAction)
          .disabled(!model.canSave)
          .help(
            String(
              localized: "Save the server URL and token, then check the connection", comment: "Tooltip of Save")
          )
          .accessibilityIdentifier("mac.settings.save")
        }
      }
      .macSettingsRow()
    }
    .macSettingsPane()
    .onChange(of: model.urlText) { tester.fieldsChanged(urlText: model.urlText, tokenText: model.tokenText) }
    .onChange(of: model.tokenText) { tester.fieldsChanged(urlText: model.urlText, tokenText: model.tokenText) }
  }

  private var status: some View {
    let status = MacConnectionStatus(isConfigured: root.isConfigured, link: root.history.link)
    return HStack(spacing: Theme.Spacing.snug) {
      Circle().fill(status.tone.color).frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
        .accessibilityHidden(true)
      Text(verbatim: status.title)
    }
    .help(status.hint ?? "")
  }
}

/// What the last probe, or the save that ran one, found: a dot and a sentence. Nothing before the first probe.
struct MacTestResultLine: View {
  let outcome: ConnectionTester.Outcome?

  var body: some View {
    if let outcome {
      let line = Self.line(for: outcome)
      HStack(spacing: Theme.Spacing.snug) {
        if outcome == .testing {
          ProgressView().controlSize(.small)
        } else {
          Circle().fill(line.color).frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
            .accessibilityHidden(true)
        }
        Text(verbatim: line.text).foregroundStyle(line.color)
      }
      .accessibilityIdentifier("mac.settings.test-result")
    }
  }

  static func line(for outcome: ConnectionTester.Outcome) -> (text: String, color: Color) {
    switch outcome {
    case .testing:
      (String(localized: "Testing…", comment: "Connection test in progress"), Theme.Ink.muted)
    case .connected:
      (String(localized: "Connected", comment: "Server connection"), Theme.Status.good)
    case .savedConnected:
      (String(localized: "Saved — connected", comment: "Connection saved and the probe passed"), Theme.Status.good)
    case .rejected:
      (String(localized: "Token rejected", comment: "Server connection"), Theme.Status.bad)
    case .unreachable:
      (
        String(
          localized: "Server not reachable — is Tailscale on?", comment: "Connection hint: the server cannot be reached"
        ),
        Theme.Status.bad
      )
    case .serverError:
      (
        String(
          localized: "Server answered with an error", comment: "Connection test: the server answered, not healthy"),
        Theme.Ink.muted
      )
    case .invalid:
      (String(localized: "Enter an https address and a token.", comment: "Settings connection error"), Theme.Status.bad)
    }
  }
}

/// The two global keys, recorded by the user: one starts and stops a take (default Control-Option-M), one opens the ask panel
/// (Control-Option-I). The system microphone is the Mac's own choice (System Settings → Sound); a take's mic rule lives in the
/// recording panel, so there is nothing more to set here.
struct MacRecordingForm: View {
  let root: MacCompositionRoot
  /// Re-read after the user records another key: a combination another app holds is refused by the system.
  @State private var voiceRegistered: Bool
  @State private var askRegistered: Bool

  init(root: MacCompositionRoot) {
    self.root = root
    _voiceRegistered = State(initialValue: root.hotkey.isRegistered)
    _askRegistered = State(initialValue: root.askHotkey.isRegistered)
  }

  var body: some View {
    Form {
      Section {
        LabeledContent(String(localized: "Start / stop key", comment: "Settings: the global recording key")) {
          KeyboardShortcuts.Recorder(for: .toggleTake) { _ in recorded() }
            .shortcutValidation {
              MacKeyConflict.askKey.validate($0, other: KeyboardShortcuts.getShortcut(for: .askIris))
            }
            .accessibilityIdentifier("mac.settings.hotkey")
        }
      } footer: {
        footer(
          registered: voiceRegistered,
          note: Text(
            "Press it anywhere to start and stop a voice memo.", comment: "Settings: what the recording key does"),
          identifier: "mac.settings.hotkey-warning")
      }
      .macSettingsRow()
      MacLiveWordsSection(model: root.speechModel)
      Section {
        LabeledContent(String(localized: "Ask Iris", comment: "Menu bar and Settings: the ask panel")) {
          KeyboardShortcuts.Recorder(for: .askIris) { _ in recorded() }
            .shortcutValidation {
              MacKeyConflict.voiceKey.validate($0, other: KeyboardShortcuts.getShortcut(for: .toggleTake))
            }
            .accessibilityIdentifier("mac.settings.ask-key")
        }
      } footer: {
        footer(
          registered: askRegistered,
          note: Text(
            "Opens a panel for a typed question over any app.",
            comment: "Tooltip of the popover's Ask Iris line and the note under the ask key in Settings"),
          identifier: "mac.settings.ask-key-warning")
      }
      .macSettingsRow()
    }
    .macSettingsPane()
  }

  private func recorded() {
    voiceRegistered = root.hotkey.isRegistered
    askRegistered = root.askHotkey.isRegistered
    root.keysChanged()
  }

  @ViewBuilder private func footer(registered: Bool, note: Text, identifier: String) -> some View {
    if registered {
      note
    } else {
      Text(
        "This key is not active. Another app may use it; record a different one.",
        comment: "Settings: a global key is cleared or taken"
      )
      .foregroundStyle(Theme.Status.warn)
      .accessibilityIdentifier(identifier)
    }
  }
}

/// The words shown while a take records need Apple's speech model of the Mac's language; here it is fetched.
struct MacLiveWordsSection: View {
  let model: MacSpeechModel

  var body: some View {
    Section {
      LabeledContent {
        control
      } label: {
        Text("Live words", comment: "Settings: the words shown while a take records")
        Text(verbatim: model.languageName)
      }
      .accessibilityIdentifier("mac.settings.live-words")
      .task {
        repeat {
          await model.refresh()
          try? await Task.sleep(for: .seconds(2))
        } while model.isFollowing && !Task.isCancelled
      }
    } footer: {
      if let note = model.note {
        Text(verbatim: note)
          .foregroundStyle(isFailed ? Theme.Status.bad : Theme.Ink.muted)
      }
    }
    .macSettingsRow()
  }

  private var isFailed: Bool {
    if case .failed = model.state { true } else { false }
  }

  @ViewBuilder private var control: some View {
    if let title = model.buttonTitle {
      Button(title) { model.startDownload() }
        .accessibilityIdentifier("mac.settings.live-words.download")
    } else if let ready = model.readyText {
      Text(verbatim: ready).foregroundStyle(Theme.Ink.muted)
    } else if case .downloading(let fraction?) = model.state {
      ProgressView(value: fraction).frame(width: Theme.Spacing.macSettingsProgressWidth)
    } else if model.state != .unsupported {
      ProgressView().controlSize(.small)
    }
  }
}

/// Launch at login (`SMAppService.mainApp`) and Quit.
struct MacGeneralForm: View {
  /// Nil under `-IrisFakeData`: no "Check for Updates…".
  let updater: Updater?
  /// Nil under `-IrisFakeData`: the switch still shows, nothing reports.
  let presence: MacPresenceReporter?
  @AppStorage(MacPresenceReporter.defaultsKey) private var keepPhoneQuiet = true
  @State private var launchAtLogin = Self.isLoginItem
  @State private var failed = false
  @State private var showsHistory = false

  var body: some View {
    Form {
      Section {
        Toggle(String(localized: "Launch Iris at login", comment: "Settings toggle"), isOn: $launchAtLogin)
          .onChange(of: launchAtLogin) { _, wanted in setLaunchAtLogin(wanted) }
          .accessibilityIdentifier("mac.settings.login")
      } footer: {
        if failed {
          Text("Could not change the login item.", comment: "Settings: the login item could not be set")
            .foregroundStyle(Theme.Status.bad)
        }
      }
      .macSettingsRow()
      Section {
        Toggle(
          String(localized: "Keep the iPhone quiet while I'm at the Mac", comment: "Settings toggle"),
          isOn: $keepPhoneQuiet
        )
        .onChange(of: keepPhoneQuiet) { _, _ in presence?.settingChanged() }
        .accessibilityIdentifier("mac.settings.quiet")
      } footer: {
        Text(
          "While you use the Mac, notices are held back from the iPhone once the Mac can receive them. Questions always reach the iPhone.",
          comment: "Settings: footer of the keep-the-iPhone-quiet switch")
      }
      .macSettingsRow()
      Section {
        LabeledContent(String(localized: "Version", comment: "Settings: the running app's version")) {
          Text(verbatim: AppVersion().display)
            .foregroundStyle(Theme.Ink.muted)
            .textSelection(.enabled)
            .accessibilityIdentifier("mac.settings.version")
        }
        if let updater { UpdateStateRow(updater: updater) }
        LabeledContent(String(localized: "What's new", comment: "Settings: the release history")) {
          Button(String(localized: "Release notes…", comment: "Opens the release history, version by version")) {
            showsHistory = true
          }
          .help(String(localized: "Every release's notes, version by version", comment: "Tooltip of Release notes…"))
          .accessibilityIdentifier("mac.settings.whatsnew")
        }
      }
      .macSettingsRow()
      Section {
        HStack {
          if let updater { CheckForUpdatesButton(updater: updater) }
          Spacer()
          Button(String(localized: "Quit Iris", comment: "Quits the menu-bar app")) {
            NSApplication.shared.terminate(nil)
          }
          .help(String(localized: "Quit the Iris menu-bar app", comment: "Tooltip of Quit Iris"))
          .accessibilityIdentifier("mac.settings.quit")
        }
      }
      .macSettingsRow()
    }
    .macSettingsPane()
    .sheet(isPresented: $showsHistory) { MacWhatsNewHistorySheet() }
  }

  /// Registered counts as on while macOS still waits for the owner's approval, so turning it off unregisters.
  private static var isLoginItem: Bool {
    switch SMAppService.mainApp.status {
    case .enabled, .requiresApproval: true
    default: false
    }
  }

  private func setLaunchAtLogin(_ wanted: Bool) {
    // The revert after a failure changes the toggle again: nothing to do when it already matches the system.
    guard wanted != Self.isLoginItem else { return }
    failed = false
    do {
      if wanted {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      failed = true
      launchAtLogin = Self.isLoginItem
    }
  }
}
