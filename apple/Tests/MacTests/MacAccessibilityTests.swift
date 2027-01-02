import AppKit
import BasaltApp
import BasaltUITesting
import IrisCore
import IrisUI
import SwiftUI
import Testing

@testable import IrisMac

/// Names and hit areas of what can be clicked on the Mac's surfaces, and the keyboard focus after each sheet of the main
/// window, both on the views hosted offscreen.
@MainActor
@Suite("Mac accessibility", .serialized, .timeLimit(.minutes(2)))
struct MacAccessibilityTests {
  /// The findings that stay, by the start of their description, each with its reason. Never a whole problem or role.
  private static let exclusions: [(finding: String, reason: String)] = [
    (#"too small: AXTextField "https://iris.example.com""#, "A Form's text field at the height macOS draws it."),
    (#"too small: AXTextField "Device token""#, "A Form's text field at the height macOS draws it."),
    (#"too small: AXCheckBox "Launch at login""#, "A Form's switch at the size macOS draws it."),
    (#"too small: AXCheckBox "Keep the iPhone quiet"#, "A Form's switch at the size macOS draws it."),
  ]

  private func loadedRoot() async -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), takeEngine: FakeTakeEngine(), permission: FakeMicrophonePermission(),
      hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey())
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    return root
  }

  private func mainWindow(_ root: MacCompositionRoot) async -> HostedView {
    let hosted = HostedView(
      MacMainWindow(root: root).environment(\.basaltDensity, .desktop), width: 1200, height: 800)
    #expect(await eventually { root.windowHistory.memos.count >= 3 })
    return hosted
  }

  private func check(_ content: some View, width: CGFloat, height: CGFloat) async throws {
    let hosted = HostedView(content.environment(\.basaltDensity, .desktop), width: width, height: height)
    defer { hosted.close() }
    try await hosted.settle(for: .seconds(1))
    try check(hosted)
  }

  private func check(_ hosted: HostedView) throws {
    let findings = try accessibilityFindings(in: hosted).map(\.description).filter { finding in
      !Self.exclusions.contains { finding.hasPrefix($0.finding) }
    }
    #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
  }

  // MARK: Walk

  @Test("the main window's controls have names and room to be clicked")
  func mainWindowWalk() async throws {
    let root = await loadedRoot()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await hosted.settle(for: .seconds(1))
    try check(hosted)
  }

  @Test("the recording panel's controls have names and room to be clicked")
  func recordingPanelWalk() async throws {
    let presets = PresetStore(
      client: FakeAPIClient(),
      cache: InMemoryPresetCache(
        PresetCatalog(items: [ModelPreset(id: "standard", label: "Standard", detail: "Everyday", isDefault: true)])))
    let model = RecordingPanelModel(
      engine: FakeTakeEngine(), permission: FakeMicrophonePermission(), isConfigured: { true }, presets: presets)
    model.toggle()
    await model.settled()
    try #require(model.offersPreset, "the model chip is part of the walk")
    try await check(RecordingPanelView(model: model), width: 480, height: 320)
    model.cancel()
    await model.settled()
  }

  @Test("the Settings panes' controls have names and room to be clicked")
  func settingsWalk() async throws {
    let root = await loadedRoot()
    let width = Theme.Spacing.macSettingsWidth
    let height: CGFloat = 500
    try await check(
      MacConnectionForm(root: root, model: root.connectionForm, tester: root.connectionTest),
      width: width, height: height)
    try await check(MacRecordingForm(root: root), width: width, height: height)
    await root.fakeAPI?.setPresets(SampleData.presets)
    await root.presetEditor.load()
    try await check(MacModelsForm(editor: root.presetEditor), width: width, height: height)
    // Login refused by macOS is the state with the most controls: the switch, the note and the button.
    let general = MacGeneralForm(
      updater: root.updater, presence: root.presence, loginItem: InMemoryLoginItem(.requiresApproval))
    try await check(general, width: width, height: height)
  }

  @Test("the menu-bar popover's controls have names and room to be clicked")
  func popoverWalk() async throws {
    let root = await loadedRoot()
    try await check(MacMenuPanel(root: root), width: Theme.Spacing.menuWidth, height: 700)
  }

  // MARK: Focus

  /// Gives the memo list the keyboard the way the app does, so there is something to come back to.
  private func enterList(_ hosted: HostedView, _ root: MacCompositionRoot) async throws {
    // The window asks for the New memo field as it opens; take the keyboard after that.
    try await hosted.settle(for: .seconds(1))
    try #require(await eventually { root.focus.pending == nil })
    root.focus.returnToList()
    try #require(await eventually { hosted.window.firstResponder is NSTableView }, "the list has the keyboard")
    // SwiftUI puts the list's identifier on it only once the tree is read, and the focus is compared by that name too.
    try #require(await eventually { element("mac.list", in: hosted.window) != nil }, "the list is named")
  }

  /// The element with this identifier in the window, as VoiceOver finds it.
  private func element(_ identifier: String, in window: NSWindow?) -> NSObject? {
    accessibilityTree(below: window?.contentView)
      .first { accessibilityRead("accessibilityIdentifier", of: $0) as? String == identifier }
  }

  /// Presses the control the way VoiceOver does, once it is there.
  private func press(_ identifier: String, in window: @escaping @MainActor () -> NSWindow?) async throws {
    try #require(await eventually { element(identifier, in: window()) != nil }, "\(identifier) is there")
    let control = try #require(element(identifier, in: window()))
    _ = control.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
  }

  @Test("the focus returns after the delete question")
  func focusAfterDelete() async throws {
    let root = await loadedRoot()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await enterList(hosted, root)
    let memo = try #require(root.windowHistory.memos.first)
    try await focusReturns(in: hosted) {
      root.deleteRequest = MacDeleteRequest(memo: memo, inWindow: true)
      #expect(await eventually { hosted.window.attachedSheet != nil }, "the question is up")
    } close: {
      root.deleteRequest = nil
      #expect(await eventually { hosted.window.attachedSheet == nil })
    }
  }

  @Test("the focus returns after the chat picker")
  func focusAfterChatPicker() async throws {
    let root = await loadedRoot()
    let api = try #require(root.fakeAPI)
    await api.setFactory("https://factory.example.com")
    await root.factory.refreshAddress()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await enterList(hosted, root)
    let memo = try #require(root.windowHistory.memos.first { $0.plainTranscript != nil })
    try await focusReturns(in: hosted) {
      root.factoryRequest = memo
      #expect(await eventually { hosted.window.attachedSheet != nil }, "the picker is up")
    } close: {
      root.factoryRequest = nil
      #expect(await eventually { hosted.window.attachedSheet == nil })
    }
  }

  @Test("the focus returns after the diagram zoom")
  func focusAfterDiagram() async throws {
    let root = await loadedRoot()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await enterList(hosted, root)
    root.selectedMemoID = SampleData.chatThreadID
    await root.detailModel(for: SampleData.chatThreadID).load()
    try await focusReturns(in: hosted) {
      try await press("thread.diagram") { hosted.window }
      #expect(await eventually { hosted.window.attachedSheet != nil }, "the diagram is up")
    } close: {
      try await press("mac.diagram.close") { hosted.window.attachedSheet }
      #expect(await eventually { hosted.window.attachedSheet == nil })
    }
  }

  @Test("the focus returns after the filter popover")
  func focusAfterFilter() async throws {
    let root = await loadedRoot()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await enterList(hosted, root)
    let isUp: @MainActor () -> Bool = { !(hosted.window.childWindows ?? []).isEmpty }
    try await focusReturns(in: hosted) {
      try await press("mac.list.filter") { hosted.window }
      #expect(await eventually { isUp() }, "the popover is up")
    } close: {
      try await press("mac.list.filter") { hosted.window }
      #expect(await eventually { !isUp() })
    }
  }

  @Test("the focus returns after the What's new sheet")
  func focusAfterWhatsNew() async throws {
    let root = await loadedRoot()
    let general = MacGeneralForm(
      updater: root.updater, presence: root.presence, loginItem: InMemoryLoginItem(.requiresApproval))
    let hosted = HostedView(
      general.environment(\.basaltDensity, .desktop), width: Theme.Spacing.macSettingsWidth,
      height: 500)
    defer { hosted.close() }
    try await hosted.settle(for: .seconds(1))
    // Nothing in a Form takes the keyboard by itself; give it to the launch-at-login switch.
    func switches(_ view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches) }
    let toggle = try #require(hosted.window.contentView.map(switches)?.first)
    try #require(hosted.window.makeFirstResponder(toggle), "a switch has the keyboard")
    try await focusReturns(in: hosted) {
      try await press("mac.settings.whatsnew") { hosted.window }
      #expect(await eventually { hosted.window.attachedSheet != nil }, "the history is up")
    } close: {
      try await press("mac.whatsnew.history.done") { hosted.window.attachedSheet }
      #expect(await eventually { hosted.window.attachedSheet == nil })
    }
  }

  @Test("the focus returns after the Details popover")
  func focusAfterDetails() async throws {
    let root = await loadedRoot()
    let hosted = await mainWindow(root)
    defer { hosted.close() }
    try await enterList(hosted, root)
    root.selectedMemoID = SampleData.chatThreadID
    let model = root.detailModel(for: SampleData.chatThreadID)
    await model.load()
    try await hosted.settle(for: .seconds(1))
    try await focusReturns(in: hosted) {
      model.isShowingDetails = true
    } close: {
      model.isShowingDetails = false
    }
  }
}
