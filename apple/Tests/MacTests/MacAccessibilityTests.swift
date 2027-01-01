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
    let model = RecordingPanelModel(
      engine: FakeTakeEngine(), permission: FakeMicrophonePermission(), isConfigured: { true })
    model.toggle()
    await model.settled()
    try await check(RecordingPanelView(model: model), width: 480, height: 320)
    model.cancel()
    await model.settled()
  }

  @Test("the Settings panes' controls have names and room to be clicked")
  func settingsWalk() async throws {
    let root = await loadedRoot()
    let width = Theme.Spacing.macSettingsWidth
    let height = Theme.Spacing.macSettingsHeight
    try await check(
      MacConnectionForm(root: root, model: root.connectionForm, tester: root.connectionTest),
      width: width, height: height)
    try await check(MacRecordingForm(root: root), width: width, height: height)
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
