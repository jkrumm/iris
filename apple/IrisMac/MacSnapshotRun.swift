#if DEBUG
  import AppKit
  import Foundation
  import IrisCapture
  import IrisCore
  import IrisUI
  import Security
  import SwiftUI
  import WebKit
  import os

  /// A window of ours that can be the key window, so the demo's pictures show a selection as the owner sees it (in a window that is
  /// not key the sidebar's selected row is the system's inactive grey: black with dim ink on the runner).
  private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
  }

  /// `-IrisMacSnapshot <directory>`: writes PNGs of the app's own windows and quits. The mini has no Screen Recording grant,
  /// so `screencapture` cannot see the app; a window renders itself without one. Used with `-IrisFakeData` and
  /// `-IrisMacPanelWindow` for the screenshot proof of a PR: the popover, the main window (a memo with a reply, one that needs a
  /// route, a thread), the Settings tabs, the onboarding window and the recording panel.
  @MainActor
  struct MacSnapshotRun {
    static let argument = "-IrisMacSnapshot"
    /// `-IrisMacDemo <directory>` with `-IrisDemoServer`/`-IrisDemoToken`/`-IrisDemoMemo`: the same pictures on the real client of the demo
    /// server (`scripts/demo-apps.ts`) instead of the fakes: the three columns on the demo memo, light and dark.
    static let demoArgument = "-IrisMacDemo"
    private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "snapshot")

    /// The panel window's title as the app localizes it (the scene is declared with `String(localized:)`).
    private static let panelTitle = String(localized: "Iris panel", comment: "Window title of the verification panel")
    private static let mainTitle = String(localized: "Iris", comment: "Main window title")
    private static let onboardingTitle = String(localized: "Welcome to Iris", comment: "Onboarding window title")

    let directory: URL
    /// A demo run (`-IrisMacDemo`): the server's own memos, no fakes.
    let isDemo: Bool
    /// `-IrisMacDemoPart a|b`: the demo walk's half. a: shell, viewer and library; b: agents, previews and posts (with the gallery).
    /// Unset: the whole walk.
    let demoPart: String?
    /// What the run found wrong with a picture; written to `FAILED.txt` at the end.
    private let problems = ProblemLog()
    let root: MacCompositionRoot
    /// Scripts what an update check found, for the Settings and badge pictures; nil when the run has no updater.
    let updateEngine: ScriptedUpdateEngine?
    /// The sample memos the main window is shown on: one with a reply, a chat thread.
    let replyMemoID: String
    /// The demo conversation of previews (a table of twelve rows, three artifacts, a board): its post with the three artifacts.
    let previewsMemoID: String?
    /// The demo conversation an agent started (two posts and an answer): its first post.
    let postsMemoID: String?
    let threadMemoID = SampleData.chatFollowUpID
    /// The sample memo with the most in its Details (six steps, an optional one failed for good), and one failed with a Retry.
    static let longestDetailsMemoID = "4e8a2c7d-91b3-4f06-8d5a-3b7e1c9f2a60"
    static let failedDetailsMemoID = "9e2c4b70-1a58-4d36-8f07-5b3a6d1c8e24"

    init?(
      arguments: [String], root: MacCompositionRoot, updateEngine: ScriptedUpdateEngine? = nil,
      replyMemoID: String = "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34"
    ) {
      let demoIndex = arguments.firstIndex(of: Self.demoArgument)
      guard let index = demoIndex ?? arguments.firstIndex(of: Self.argument), arguments.indices.contains(index + 1)
      else { return nil }
      directory = URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
      isDemo = demoIndex != nil
      let partFlag = arguments.firstIndex(of: "-IrisMacDemoPart")
      demoPart = partFlag.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      self.root = root
      self.updateEngine = updateEngine
      let demoMemo = DemoConnection.memoID(arguments: arguments)
      self.replyMemoID = demoIndex == nil ? replyMemoID : demoMemo ?? replyMemoID
      previewsMemoID = demoIndex == nil ? nil : DemoConnection.previewsMemoID(arguments: arguments)
      postsMemoID = demoIndex == nil ? nil : DemoConnection.postsMemoID(arguments: arguments)
    }

    func run() async {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      } catch {
        Self.logger.error("snapshot directory not created: \(String(describing: error), privacy: .public)")
      }
      if isDemo {
        await runDemo()
        return
      }
      try? await Task.sleep(for: .seconds(4))
      await writeMenuPictures()
      await writeMainWindow()
      await seedSampleLibrary()
      await writeLibrary()
      await writeListStates()
      await writeMenuListStates()
      await writeSettings()
      await writeOnboarding()
      await writeRecordingPanel()
      // A long microphone name must not widen the panel: the chip cuts it in the middle.
      let long = InputPort(
        uid: "fake-long", name: "Yeti Nano Professional Studio Condenser Microphone (USB)", kind: .usb)
      root.fakeTake?.setMicrophones(Microphones(inputs: [FakeAudioDeviceDirectory.builtIn, long], current: long))
      await writeRecordingPanel(as: "recording-longmic")
      await writeRefusedPanel()
      await writePanelWithoutPreview()
      await writeArtifactScreens()
      await writeAgents()
      await writeAskPanel()
      await writeReceiver()
      finish()
    }

    /// The conversation pane of a conversation that came from a factory chat, light and dark: the composer's first line says who
    /// gets the words. Last, because it changes the sample conversation.
    private func writeReceiver() async {
      guard let fake = root.fakeAPI else { return }
      await fake.setChats(true)
      await root.factory.refreshAddress()
      do {
        try await fake.markFromChat(memoID: SampleData.hermesThreadID)
      } catch {
        problems.add("window-receiver: the sample conversation could not be marked as from a chat")
        return
      }
      let model = root.detailModel(for: SampleData.hermesThreadID)
      await model.load()
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let size = NSSize(width: 560, height: 640)
        let host = NSHostingView(
          rootView: MacMemoDetailPane(root: root, model: model, player: MacAudioPlayer())
            .tint(Theme.Accent.fill)
            .environment(\.replyImageStore, root.replyImages)
            .environment(\.artifactStore, root.artifacts)
            .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "window-receiver\(suffix)", chrome: false)
        window.close()
      }
    }

    /// Writes `FAILED.txt` when a picture of this run had a problem, then quits.
    private func finish() {
      if !problems.lines.isEmpty {
        let text = problems.lines.joined(separator: "\n") + "\n"
        // swiftlint:disable:next silent_write - snapshot tooling: a missing report file fails the run that reads it
        try? text.write(to: directory.appending(path: "FAILED.txt"), atomically: true, encoding: .utf8)
      }
      NSApp.terminate(nil)
    }

    /// The demo run: waits for the demo memo to arrive from the server, then draws the three columns on it, light and dark. A memo that
    /// never arrives writes `FAILED.txt` instead of the pictures, so the job fails with the reason.
    private func runDemo() async {
      var arrived = false
      for _ in 0..<60 {
        await root.history.load()
        if root.history.memos.contains(where: { $0.id == replyMemoID }) {
          arrived = true
          break
        }
        try? await Task.sleep(for: .seconds(1))
      }
      guard arrived else {
        let reason = "the demo memo did not arrive from the demo server within 60 s"
        Self.logger.error("\(reason, privacy: .public)")
        // swiftlint:disable:next silent_write - snapshot tooling: a missing report file fails the run that reads it
        try? reason.write(to: directory.appending(path: "FAILED.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
        return
      }
      await root.windowHistory.load()
      // The conversation pane reads the thread, its question and its artifacts over the wire.
      try? await Task.sleep(for: .seconds(4))
      // Two hosted parts keep each walk under its deadline (a single walk ran past 4 min on a slow runner); each part is a
      // whole app run, so the two pictures of a window never come from different runs.
      if demoPart != "b" {
        await writeShell()
        await writeViewer()
        await writeLibrary()
      }
      if demoPart != "a" {
        // The pins the demo server holds, beside the questions.
        await root.loadAgents()
        root.scope = .agents
        await writeAgentsPane(as: "window-agents")
        await writePreviews()
        await writePosts()
      }
      finish()
    }

    /// The conversation of previews and the artifact list in a grid, light and dark: the cards the owner sees, not the sample's.
    private func writePreviews() async {
      guard let previewsMemoID else {
        problems.add("window-previews: the run was not given the conversation of previews")
        return
      }
      let player = MacAudioPlayer()
      let model = root.detailModel(for: previewsMemoID)
      await writeHosted(as: "window-previews", size: NSSize(width: 760, height: Theme.Spacing.windowHeight)) {
        MacMemoDetailPane(root: root, model: model, player: player)
          .environment(\.replyImageStore, root.replyImages)
          .environment(\.artifactStore, root.artifacts)
      }
      let gallery = root.makeGallery()
      await gallery.load()
      await writeHosted(as: "window-gallery", size: NSSize(width: 1000, height: Theme.Spacing.windowHeight)) {
        MacArtifactGallery(model: gallery, makeViewer: root.viewerRequest(for:))
          .environment(\.artifactStore, root.artifacts)
          .environment(\.artifactIslandBudget, ArtifactIslandBudget(maxLive: 10))
      }
    }

    /// The window on the conversation an agent started, light and dark: the sidebar's badge, the unread row above the read ones, and the
    /// conversation with its two posts and the answer. Drawn hosted, so the read mark (set after a second in the front window) has not
    /// moved by the time of the picture.
    private func writePosts() async {
      guard let postsMemoID else {
        problems.add("window-posts: the run was not given the conversation of posts")
        return
      }
      root.scope = .chats
      root.windowHistory.select(scope: .chats)
      await root.windowHistory.load()
      await root.history.load()
      root.selectedMemoID = postsMemoID
      let player = MacAudioPlayer()
      let model = root.detailModel(for: postsMemoID)
      let size = NSSize(width: Theme.Spacing.windowWidth, height: Theme.Spacing.windowHeight)
      await writeHosted(as: "window-posts", size: size) {
        HStack(spacing: 0) {
          MacSidebar(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
          Theme.Surface.hairline.frame(width: 1)
          MacMemoList(root: root, model: root.windowHistory, player: player)
            .frame(width: Theme.Spacing.windowListIdeal)
          Theme.Surface.hairline.frame(width: 1)
          MacMemoDetailPane(root: root, model: model, player: player)
            .environment(\.replyImageStore, root.replyImages)
            .environment(\.artifactStore, root.artifacts)
        }
      }
    }

    /// The popover's content in a window of ours, light and dark. The panel window keeps the first appearance it was drawn in (a later
    /// switch never reached its picture: `menu` and `menu-dark` were the same file), a fresh host is drawn in the one it is given.
    private func writeMenuPictures() async {
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let host = NSHostingView(rootView: MacMenuPanel(root: root))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "menu\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The main window with a memo that has a reply and a chat thread selected.
    private func writeMainWindow() async {
      root.show(replyMemoID, source: "snapshot")
      try? await Task.sleep(for: .seconds(3))
      resize(windowTitled: Self.mainTitle, width: Theme.Spacing.windowWidth, height: Theme.Spacing.windowHeight)
      try? await Task.sleep(for: .seconds(1))
      await writeLight(windowTitled: Self.mainTitle, as: "window-all")
      await writeDark(windowTitled: Self.mainTitle, as: "window-all-dark")
      await writeShell()
      await writeConversationPlayer()
      await writeSpeakerMenu()
      await writeToolbarStrips()
      await writeTooltips()
      await writeShellStates()
      // The memo with a run's steps: waterfall, copy rows, tools, ids.
      await writeDetails(memoID: replyMemoID, names: [("window-details", .aqua), ("window-details-dark", .darkAqua)])
      root.selectedMemoID = threadMemoID
      try? await Task.sleep(for: .seconds(2))
      await write(windowTitled: Self.mainTitle, as: "window-thread")
      // The diagram of the first answer has been fetched by now. The conversation opens at its end, so the diagram is above.
      scrollConversationToTop()
      try? await Task.sleep(for: .seconds(2))
      await write(windowTitled: Self.mainTitle, as: "window-chat-mermaid")
      // The conversation: Previous and Next between its answers.
      await writeDetails(memoID: threadMemoID, names: [("window-details-thread", .aqua)])
      // A turn in flight: the pending bubble with the pipeline's dashes.
      root.selectedMemoID = SampleData.hermesFollowUpID
      try? await Task.sleep(for: .seconds(2))
      await write(windowTitled: Self.mainTitle, as: "window-running")
      await writeStreaming(memoID: SampleData.hermesFollowUpID)
      // A thread that cannot be read: its own reply and transcript show, with the reason (another memo in between drops the cached model).
      root.selectedMemoID = replyMemoID
      try? await Task.sleep(for: .seconds(1))
      await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .thread)
      root.selectedMemoID = threadMemoID
      try? await Task.sleep(for: .seconds(2))
      await write(windowTitled: Self.mainTitle, as: "window-thread-failed")
      // A transcript continued with a second recording: one document of both parts.
      root.selectedMemoID = SampleData.transcriptThreadID
      try? await Task.sleep(for: .seconds(3))
      await write(windowTitled: Self.mainTitle, as: "window-transcript")
      await writeTranscriptPane()
      // The transcript memo's Details at desktop density, light and dark.
      await writeDetails(
        memoID: SampleData.transcriptThreadID,
        names: [("window-details-transcript", .aqua), ("window-details-transcript-dark", .darkAqua)])
      // The longest Details the samples have (six steps, an optional step that failed for good, Hermes' tools), and a failed memo with Retry.
      await writeDetails(
        memoID: Self.longestDetailsMemoID,
        names: [("window-details-longest", .aqua), ("window-details-longest-dark", .darkAqua)])
      await writeDetails(memoID: Self.failedDetailsMemoID, names: [("window-details-failed", .aqua)])
      root.selectedMemoID = replyMemoID
      await writeDeleteDialog()
      root.scope = .favorites
      try? await Task.sleep(for: .seconds(2))
      await write(windowTitled: Self.mainTitle, as: "window-filtered")
      root.scope = .chats
      await writeTranscribeAndFilter()
      await writeNarrowWindow()
      await writeNewMemo()
    }

    /// The composer's model pop-up, open: the window with the system's menu above it. Opening it tracks the mouse on this thread
    /// until the menu closes, so a timer of the tracking loop takes the picture and closes it.
    private func writeModelMenu(as name: String, appearance: NSAppearance.Name) async {
      guard let window = NSApp.windows.first(where: { $0.title == Self.mainTitle && $0.isVisible }),
        let content = window.contentView,
        let button = Self.popUpButtons(in: content).first(where: { button in
          (button.itemTitles + [button.title]).contains { $0.contains(" · ") }
        })
      else {
        problems.add("\(name): no model pop-up in the main window")
        return
      }
      let before = NSApp.appearance
      NSApp.appearance = NSAppearance(named: appearance)
      defer { NSApp.appearance = before }
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      let file = directory.appending(path: "\(name).png")
      let timer = Timer(timeInterval: 1.5, repeats: false) { _ in
        MainActor.assumeIsolated {
          if let image = MacWindowCapture.windowImage(window, includingSheet: true),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
          {
            // swiftlint:disable:next silent_write - snapshot tooling: a missing picture fails the run that expects it
            try? png.write(to: file)
          }
          button.menu?.cancelTracking()
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      button.performClick(nil)
    }

    private static func popUpButtons(in view: NSView) -> [NSPopUpButton] {
      if let button = view as? NSPopUpButton { return [button] }
      return view.subviews.flatMap { popUpButtons(in: $0) }
    }

    /// The main window at the widths below the full form: the list or the chat alone, both without the sidebar, and Agents.
    private func writeNarrowWindow() async {
      let height = Theme.Spacing.windowHeight
      func pictures(_ name: String) async {
        try? await Task.sleep(for: .seconds(1))
        await writeLight(windowTitled: Self.mainTitle, as: name)
        await writeDark(windowTitled: Self.mainTitle, as: "\(name)-dark")
      }
      root.selectedMemoID = replyMemoID
      resize(windowTitled: Self.mainTitle, width: 700, height: height)
      await pictures("window-700")
      resize(windowTitled: Self.mainTitle, width: Theme.Spacing.windowMinWidth, height: height)
      await pictures("window-480-chat")
      // The narrowest window at the largest text, where something would be cut first.
      root.textSize.set(MacTextScale.steps.count - 1)
      await pictures("window-480-largest")
      root.textSize.set(MacTextScale.standardStep)
      root.backToChats()
      await pictures("window-480-list")
      await root.seedSampleAgents()
      await root.loadAgents()
      root.scope = .agents
      await pictures("window-480-agents")
      root.scope = .chats
      resize(windowTitled: Self.mainTitle, width: Theme.Spacing.windowWidth, height: height)
      try? await Task.sleep(for: .seconds(1))
    }

    /// The sidebar and toolbar in the states the shell changes: the server not reachable (the connection line appears), then back
    /// (it goes), and an update waiting (the toolbar badge).
    private func writeShellStates() async {
      // Two favorites, so the sidebar shows its count.
      for memo in root.history.memos.prefix(2) {
        _ = try? await root.fakeAPI?.setFlags(id: memo.id, done: nil, favorite: true, archived: nil)
      }
      await root.history.load()
      try? await Task.sleep(for: .seconds(1))
      await writeSidebar(as: "sidebar-connected")
      // The list stays down for the pictures: a single queued failure can go to the poll's load, and a late event sets the link
      // live again, so the pictures wait for the state and the run says when it did not hold.
      await root.fakeAPI?.setListDown(true)
      for _ in 0..<10 {
        await root.history.load()
        try? await Task.sleep(for: .seconds(1))
        if root.history.link == .unreachable { break }
      }
      await write(windowTitled: Self.mainTitle, as: "window-unreachable")
      await writeSidebar(as: "sidebar-unreachable")
      if root.history.link != .unreachable {
        problems.add("sidebar-unreachable: the server was not shown as unreachable")
      }
      await root.fakeAPI?.setListDown(false)
      await root.history.load()
      try? await Task.sleep(for: .seconds(1))
      updateEngine?.status = .available(version: "0.3.2", build: "820")
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: Self.mainTitle, as: "window-update")
      updateEngine?.status = .upToDate
    }

    /// The toolbar's audio controls and the speaker's menu: the main window's toolbar comes out blank on a host whose window server has
    /// no display, and a menu is a window of the system's that the window server answers 2 x 1 pixels for. So the toolbar's own
    /// ``MacSpeakerMenu`` and ``MacRecordingButton`` are hosted in a strip of ours, and the menu's entries (``MacSpeakerEntries``) under it, in
    /// the menu's material.
    private func writeSpeakerMenu() async {
      guard let memo = try? await root.fakeAPI?.memo(id: replyMemoID).memo else { return }
      let player = MacAudioPlayer()
      let host = NSHostingView(
        rootView: VStack(alignment: .leading, spacing: Theme.Spacing.cozy) {
          HStack(spacing: Theme.Spacing.cozy) {
            MacSpeakerMenu(root: root, player: player, memo: memo)
            MacRecordingButton(root: root, player: player, memo: memo)
          }
          .labelStyle(.iconOnly)
          VStack(alignment: .leading, spacing: Theme.Spacing.snug) { MacSpeakerEntries(onRead: { _ in }) }
            .buttonStyle(.plain)
            .padding(Theme.Spacing.cozy)
            .background(.regularMaterial, in: .rect(cornerRadius: Theme.Spacing.cozy))
        }
        .padding(Theme.Spacing.inset)
        .background(Theme.Surface.background))
      host.frame = NSRect(origin: .zero, size: host.fittingSize)
      let window = Self.standaloneWindow(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = host
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      await write(window, as: "speaker-menu", chrome: false)
      window.close()
    }

    /// The detail toolbar of a conversation memo (Copy is a menu: transcript and reply) and of a transcript memo (Copy is a button), light
    /// and dark, in a strip of ours on the window's own tint: no control may draw in the accent. The strip carries the controls
    /// of the real toolbar (``MacDetailToolbar``); the window's own toolbar comes out blank on a host with no display.
    private func writeToolbarStrips() async {
      let player = MacAudioPlayer()
      let memos: [(String, String)] = [("conversation", replyMemoID), ("transcript", SampleData.transcriptThreadID)]
      for (kind, id) in memos {
        let model = root.detailModel(for: id)
        await model.load()
        guard let memo = model.memo else { continue }
        let bar = MacDetailToolbar(root: root, model: model, player: player, memo: memo)
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
          let host = NSHostingView(
            rootView: HStack(spacing: Theme.Spacing.cozy) {
              HStack(spacing: Theme.Spacing.snug) { bar.primary }
              HStack(spacing: Theme.Spacing.snug) { bar.flags }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .tint(Theme.Accent.fill)
            .padding(Theme.Spacing.inset)
            .background(Theme.Surface.background))
          host.appearance = NSAppearance(named: appearance)
          host.frame = NSRect(origin: .zero, size: host.fittingSize)
          let window = Self.standaloneWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
          window.appearance = NSAppearance(named: appearance)
          window.contentView = host
          window.orderFrontRegardless()
          try? await Task.sleep(for: .seconds(1))
          await write(window, as: "window-toolbar-detail-\(kind)\(suffix)", chrome: false)
          window.close()
        }
      }
    }

    /// The tooltip beside the control it belongs to, light and dark: a toolbar icon, a disabled one, one with a key, and a long German
    /// text that wraps at 260 pt. The tooltip is drawn in place (no hover on a host with no display); the panel, the delay and the
    /// placement are covered by the unit tests.
    private func writeTooltips() async {
      let cases: [(name: String, symbol: String, tip: MacTip)] = [
        ("icon", "info.circle", MacMemoControl.details.tip()),
        ("disabled", "trash", MacMemoControl.delete.tip(disabledBecause: MacMemoControl.deleteRunning)),
        (
          "shortcut", "square.and.pencil",
          MacTip("New memo", "Open the New memo page in the main window", shortcut: "⌘N")
        ),
        (
          "long-de", "doc.on.doc",
          MacTip(
            "Transkript kopieren",
            "Kopiert das gesamte Transkript dieses Memos, auch jede später angehängte Aufnahme, als reinen Text in die Zwischenablage.",
            shortcut: "⇧⌘C")
        ),
      ]
      for (name, symbol, tip) in cases {
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
          let host = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
              Image(systemName: symbol)
                .foregroundStyle(Theme.Ink.primary)
                .frame(width: 28, height: 28)
                .background(Theme.Surface.subtle, in: .rect(cornerRadius: Theme.Radius.control))
              MacTooltipView(tip: tip)
            }
            .padding(Theme.Spacing.inset)
            .background(Theme.Surface.background))
          host.appearance = NSAppearance(named: appearance)
          host.frame = NSRect(origin: .zero, size: host.fittingSize)
          let window = Self.standaloneWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
          window.appearance = NSAppearance(named: appearance)
          window.contentView = host
          window.orderFrontRegardless()
          try? await Task.sleep(for: .seconds(0.5))
          await write(window, as: "tooltip-\(name)\(suffix)", chrome: false)
          window.close()
        }
      }
    }

    /// The transcript memo's pane alone in a window of ours, light and dark: the Transcript section with its Copy button.
    private func writeTranscriptPane() async {
      let player = MacAudioPlayer()
      let size = NSSize(width: 760, height: 520)
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: MacMemoDetailPane(
            root: root, model: root.detailModel(for: SampleData.transcriptThreadID), player: player
          )
          .tint(Theme.Accent.fill)
          .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "window-transcript-pane\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The sidebar alone in a window of ours: the main window's own picture comes out blank on a host whose window server has no
    /// display for it, and the sidebar is what the connection line and the Favorites count change.
    private func writeSidebar(as name: String, appearance: NSAppearance.Name = .aqua) async {
      let host = NSHostingView(
        rootView: MacSidebar(root: root).frame(width: 240, height: 420).background(Theme.Surface.background))
      host.frame = NSRect(x: 0, y: 0, width: 240, height: 420)
      host.appearance = NSAppearance(named: appearance)
      let window = Self.standaloneWindow(
        contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.title = "Iris sidebar snapshot"
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      await write(window, as: name)
      window.close()
    }

    /// The sidebar, the list and the open conversation side by side in a window of ours, light and dark: the main window's own picture
    /// comes out blank on a host whose window server has no display, and this is what shows the three columns as one palette.
    private func writeShell() async {
      let player = MacAudioPlayer()
      let size = NSSize(width: Theme.Spacing.windowWidth, height: Theme.Spacing.windowHeight)
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: HStack(spacing: 0) {
            MacSidebar(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
            Theme.Surface.hairline.frame(width: 1)
            MacMemoList(root: root, model: root.windowHistory, player: player)
              .frame(width: Theme.Spacing.windowListIdeal)
            Theme.Surface.hairline.frame(width: 1)
            MacMemoDetailPane(root: root, model: root.detailModel(for: replyMemoID), player: player)
          }
          .tint(Theme.Accent.fill)
          .environment(\.replyImageStore, root.replyImages)
          .environment(\.artifactStore, root.artifacts)
          .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        // A sidebar row selected in a window of an inactive app is drawn as the unemphasized selection (a black pill in the headless
        // window, with the row's own ink on it): the demo's pictures show the app as the owner sees it, active.
        if isDemo {
          NSApp.activate()
          window.makeKeyAndOrderFront(nil)
        }
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "window-shell\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The list while its first page is on the way, and over saved rows while the server is not reached: each over a server and a
    /// model of its own, so no other picture's list changes.
    private func writeListStates() async {
      let player = MacAudioPlayer()
      let size = NSSize(width: Theme.Spacing.windowListIdeal, height: 520)
      let server = "snapshot"
      func list(_ model: HistoryModel) -> MacMemoList { MacMemoList(root: root, model: model, player: player) }

      let slow = FakeAPIClient()
      var gates: [FakeAPIClient.Gate] = []
      for _ in 0..<4 { gates.append(await slow.hold(.listMemos)) }
      let loading = HistoryModel(client: slow)
      await writeHosted(as: "window-list-loading", size: size) { list(loading) }
      for gate in gates { gate.release() }

      let fake = FakeAPIClient()
      await SampleData.seed(fake, now: Date())
      let folder = FileManager.default.temporaryDirectory.appending(path: "iris-snapshot-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: folder) }
      let store = HistorySnapshotStore(folder: folder, server: server, delay: .zero)
      let first = HistoryModel(client: fake, serverKey: { server }, snapshots: store)
      await first.load()
      try? await Task.sleep(for: .seconds(1))
      await fake.setListDown(true)
      let offline = HistoryModel(client: fake, serverKey: { server }, snapshots: store)
      await offline.load()
      if offline.offlineSince == nil { problems.add("window-list-offline: the list has no saved rows") }
      await writeHosted(as: "window-list-offline", size: size) { list(offline) }
    }

    /// The popover while its first page is on the way, and on saved rows with the server not reached. Each is a composition of its
    /// own, as at a launch: the run's root has its list already.
    private func writeMenuListStates() async {
      let folder = FileManager.default.temporaryDirectory.appending(path: "iris-menu-snapshot-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: folder) }
      let credentials = InMemoryCredentialStore()
      do {
        // Rows are saved per server: without a saved connection there is no server to keep them for.
        if let connection = ConnectionCredentials(urlText: "https://iris.example.com", token: "token") {
          try credentials.save(connection)
        }
      } catch {
        problems.add("menu-offline: the sample connection was not saved: \(error)")
        return
      }
      let server = (try? credentials.read())?.serverKey
      func launch() -> MacCompositionRoot {
        MacCompositionRoot(
          arguments: [MacCompositionRoot.fakeDataArgument], credentials: credentials,
          historySnapshots: HistorySnapshotStore(folder: folder, server: server, delay: .zero))
      }

      // Not begun: nothing has answered and nothing has failed.
      let loading = launch()
      await writeHosted(as: "menu-loading", size: nil) { MacMenuPanel(root: loading) }

      let first = launch()
      first.begin()
      for _ in 0..<20 where !first.history.hasLoaded { try? await Task.sleep(for: .milliseconds(250)) }
      // The rows are written off the main actor.
      try? await Task.sleep(for: .seconds(1))
      let offline = launch()
      await offline.fakeAPI?.setListDown(true)
      offline.begin()
      for _ in 0..<20 where offline.history.offlineSince == nil { try? await Task.sleep(for: .milliseconds(250)) }
      if offline.history.offlineSince == nil { problems.add("menu-offline: the popover has no saved rows") }
      await writeHosted(as: "menu-offline", size: nil) { MacMenuPanel(root: offline) }
    }

    /// One favorite, one archived memo and two favorites for the count, so no library entry of the fakes is empty.
    private func seedSampleLibrary() async {
      await root.history.load()
      let memos = root.history.memos.filter { $0.id != replyMemoID }
      for memo in memos.filter({ $0.mode != .transcribe }).prefix(2) {
        _ = try? await root.fakeAPI?.setFlags(id: memo.id, done: nil, favorite: true, archived: nil)
      }
      if let last = memos.last(where: { $0.mode != .transcribe }) {
        _ = try? await root.fakeAPI?.setFlags(id: last.id, done: nil, favorite: nil, archived: true)
      }
      await root.history.load()
    }

    /// The sidebar beside the list for the main list on each value of the switch, for Favorites and for Archive (Agents has its
    /// own picture), then what the filter button's popover holds, light and dark.
    private func writeLibrary() async {
      let cases: [(name: String, scope: MacLibraryScope, view: HistoryScope)] = [
        ("chats", .chats, .chats), ("transcripts", .chats, .transcripts), ("all", .chats, .all),
        ("favorites", .favorites, .chats), ("archive", .archive, .chats),
      ]
      let player = MacAudioPlayer()
      let size = NSSize(width: Theme.Spacing.windowSidebarIdeal + Theme.Spacing.windowListIdeal + 1, height: 520)
      for entry in cases {
        root.scope = entry.scope
        root.windowHistory.select(scope: entry.view)
        await root.windowHistory.load()
        await writeHosted(as: "window-library-\(entry.name)", size: size) {
          HStack(spacing: 0) {
            MacSidebar(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
            Theme.Surface.hairline.frame(width: 1)
            MacMemoList(root: root, model: root.windowHistory, player: player)
          }
        }
      }
      root.scope = .chats
      root.windowHistory.select(scope: .chats)
      await root.windowHistory.load()
      if let kind = root.filterKinds.first { root.toggleKindFilter(kind) }
      root.toggleStateFilter(.notified)
      await writeHosted(as: "window-filter", size: nil) {
        MacListFilter(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
      }
      root.clearKindAndStateFilter()
      await root.windowHistory.load()
    }

    /// A view of the app in a window of ours, light and dark, as `<name>.png` and `<name>-dark.png`. `size` nil: the view's own.
    private func writeHosted(as name: String, size: NSSize?, @ViewBuilder _ content: () -> some View) async {
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: content()
            .tint(Theme.Accent.fill)
            .background(Theme.Surface.background))
        host.appearance = NSAppearance(named: appearance)
        let frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        host.frame = frame
        let window = Self.standaloneWindow(
          contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        // Active, so the sidebar is drawn as the owner sees it: an inactive window dims its labels and its selection.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(1))
        await write(window, as: "\(name)\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The viewer on the demo conversation's chart, light and dark: the app's own `ArtifactViewer`, found through the artifact list and
    /// opened from its request as the artifact window does.
    private func writeViewer() async {
      let gallery = root.makeGallery()
      await gallery.load()
      guard let item = gallery.items.first(where: { $0.kind == .show && $0.title == "Kosten pro Monat" }),
        let request = await root.viewerRequest(for: item)
      else {
        problems.add("window-viewer: the chart of the demo conversation is not in the artifact list")
        return
      }
      let size = NSSize(width: 760, height: 560)
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: ArtifactViewer(request: request)
            .environment(\.artifactStore, root.artifacts)
            .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "window-viewer\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The conversation pane alone, light and dark, with the whole reply of the first answer playing: every answer carries the inline
    /// player (round pause or play button, scrubber, time left, the form menu), the playing one part way through.
    private func writeConversationPlayer() async {
      guard let memo = try? await root.fakeAPI?.memo(id: threadMemoID).memo else { return }
      let size = NSSize(width: 560, height: 640)
      // At the system's text size and at the largest step.
      let largest = MacTextScale.steps[MacTextScale.steps.count - 1]
      for (suffix, appearance, scale) in [
        ("", NSAppearance.Name.aqua, CGFloat(1)), ("-dark", .darkAqua, 1), ("-largest", .aqua, largest),
        ("-largest-dark", .darkAqua, largest),
      ] {
        let player = MacAudioPlayer()
        let host = NSHostingView(
          rootView: MacMemoDetailPane(root: root, model: root.detailModel(for: threadMemoID), player: player)
            .tint(Theme.Accent.fill)
            .environment(\.replyImageStore, root.replyImages)
            .environment(\.artifactStore, root.artifacts)
            .environment(\.macTextScale, scale)
            .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1))
        // The whole reply is the longer silent clip, so it still plays when the picture is taken.
        player.start(memo.id, .reply(.full), request: root.mediaSource.speech(for: memo, variant: .full))
        try? await Task.sleep(for: .seconds(2))
        await write(window, as: "window-conversation\(suffix)", chrome: false)
        player.stop()
        window.close()
      }
    }

    /// The main window's toolbar actions (New memo, Transcribe, and Stop while a take runs) hosted in a strip of ours, light and
    /// dark, and the main window with an active kind and state filter. The window's own toolbar comes out blank on a host with no
    /// display.
    private func writeTranscribeAndFilter() async {
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        for recording in [false, true] {
          let host = NSHostingView(
            rootView: HStack(spacing: Theme.Spacing.cozy) {
              Button(
                String(localized: "New memo", comment: "Main window toolbar: opens the New memo page"),
                systemImage: "square.and.pencil"
              ) {}
              if recording {
                Button(String(localized: "Stop", comment: "Stops the take"), systemImage: "stop.fill") {}
              } else {
                MacTranscribeButton(root: root)
              }
            }
            .labelStyle(.titleAndIcon)
            .padding(Theme.Spacing.inset)
            .background(Theme.Surface.background))
          host.appearance = NSAppearance(named: appearance)
          host.frame = NSRect(origin: .zero, size: host.fittingSize)
          let window = Self.standaloneWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
          window.appearance = NSAppearance(named: appearance)
          window.contentView = host
          window.orderFrontRegardless()
          try? await Task.sleep(for: .seconds(1))
          await write(window, as: "window-toolbar-\(recording ? "stop" : "transcribe")\(suffix)", chrome: false)
          window.close()
        }
      }
      if let kind = root.filterKinds.first {
        root.toggleKindFilter(kind)
        root.toggleStateFilter(.notified)
        try? await Task.sleep(for: .seconds(1))
        await write(windowTitled: Self.mainTitle, as: "window-filter-active")
        root.clearKindAndStateFilter()
      }
    }

    /// The open conversation's Details popover content (steps, copy rows, ids; Previous and Next between its answers), light and dark.
    /// The popover is a window of its own that the window server answers 2 x 1 pixels for, so its view is hosted in a window of
    /// ours and drawn from there.
    private func writeDetails(memoID: String, names: [(String, NSAppearance.Name)]) async {
      let model = root.detailModel(for: memoID)
      // The steps are read from the server; a model nobody has shown yet has none to draw.
      if root.selectedMemoID != memoID {
        root.show(memoID, source: "snapshot")
        try? await Task.sleep(for: .seconds(3))
      }
      for (name, appearance) in names {
        let host = NSHostingView(
          rootView: MacMemoDetailsPopover(root: root, model: model).background(Theme.Surface.background))
        host.appearance = NSAppearance(named: appearance)
        let size = host.fittingSize
        let window = Self.standaloneWindow(
          contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: appearance)
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1))
        await write(window, as: name, chrome: false)
        window.close()
      }
    }

    /// The Delete of the open memo: the main window with its confirmation sheet (Delete, Archive instead, Cancel). The sheet is a window
    /// of its own, so the picture is the screen's rectangle of the main window with the windows above it.
    private func writeDeleteDialog() async {
      guard let row = root.windowHistory.memos.first(where: { $0.id == replyMemoID || $0.rowID == replyMemoID }) else {
        return
      }
      MacMemoActions(root: root, model: root.windowHistory).requestDelete(row)
      try? await Task.sleep(for: .seconds(2))
      guard let window = NSApp.windows.first(where: { $0.title == Self.mainTitle && $0.isVisible }) else {
        root.deleteRequest = nil
        return
      }
      // The sheet is a window of its own: its picture, else the parent's rectangle.
      Self.logger.notice("delete dialog sheet attached: \(window.attachedSheet != nil, privacy: .public)")
      if let sheet = window.attachedSheet {
        await write(sheet, as: "window-delete-dialog")
      } else {
        await write(window, as: "window-delete-dialog", sheet: true)
      }
      root.deleteRequest = nil
      try? await Task.sleep(for: .seconds(1))
    }

    /// The New memo page, empty and with a draft; then the draft sent through the fake outbox: the new memo opens with its question
    /// and the pending answer, and a moment later with the fake answer.
    private func writeNewMemo() async {
      root.newMemo()
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: Self.mainTitle, as: "window-new")
      let composer = root.composer(for: nil)
      // l10n:ignore sample text typed into the field
      composer.text = "Draft a short status update for the Friday release."
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: Self.mainTitle, as: "window-composer")
      await writeDark(windowTitled: Self.mainTitle, as: "window-composer-dark")
      await writeModelMenu(as: "window-model-menu", appearance: .aqua)
      await writeModelMenu(as: "window-model-menu-dark", appearance: .darkAqua)
      await root.sendTyped(composer, mode: .hermes)
      try? await Task.sleep(for: .seconds(1.6))
      await write(windowTitled: Self.mainTitle, as: "window-sent")
      try? await Task.sleep(for: .seconds(2.4))
      await write(windowTitled: Self.mainTitle, as: "window-answered")
    }

    /// The running turn of the open conversation as the event stream fills it: the steps Hermes takes (one done, one running, a line
    /// it said between them), then the text so far with the steps above it.
    private func writeStreaming(memoID: String) async {
      guard let fake = root.fakeAPI else { return }
      func step(_ number: Int, _ tool: String, _ state: String, _ title: String, detail: String? = nil, ms: Int? = nil)
        -> ServerEvent
      {
        .memoActivity(
          MemoActivity(
            id: memoID, attempt: 1, tool: tool, step: number, state: state, title: title, detail: detail, ms: ms))
      }
      // l10n:ignore sample steps of a running turn
      fake.emit(step(1, "web", "started", "Searching the web", detail: "Friday release status"))
      // l10n:ignore sample steps of a running turn
      fake.emit(step(1, "web", "done", "Searching the web", detail: "Friday release status", ms: 1_800))
      // l10n:ignore sample line between tools
      fake.emit(step(2, "commentary", "done", "The status page is current, checking the open reviews."))
      // l10n:ignore sample step of a running turn
      fake.emit(step(3, "terminal", "started", "reports list", detail: "open reviews"))
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: Self.mainTitle, as: "window-steps")
      // l10n:ignore sample text of a streamed answer
      let pieces = [
        "The Friday release is on track. ", "Two reviews are still open and the migration ", "has run on staging.",
      ]
      for (offset, piece) in pieces.enumerated() {
        fake.emit(.memoDelta(MemoDelta(id: memoID, attempt: 1, seq: offset + 1, text: piece)))
      }
      try? await Task.sleep(for: .seconds(1.5))
      await write(windowTitled: Self.mainTitle, as: "window-streaming")
    }

    /// The Agents view with the sample questions and pins, light and dark: the sidebar (Agents selected, with its count) and the wide
    /// pane in a window of ours (the main window's own picture comes out blank on a host with no display).
    private func writeAgents() async {
      await root.seedSampleAgents()
      await root.loadAgents()
      root.scope = .agents
      await writeAgentsPane(as: "agents")
    }

    /// The sidebar and the Agents view, light and dark, as `<name>.png` and `<name>-dark.png`.
    func writeAgentsPane(as name: String) async {
      let size = NSSize(width: 1320, height: Theme.Spacing.windowHeight)
      for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
        let islands = ArtifactIslandBudget(maxLive: 10)
        let host = NSHostingView(
          rootView: HStack(spacing: 0) {
            MacSidebar(root: root).frame(width: Theme.Spacing.windowSidebarIdeal)
            Theme.Surface.hairline.frame(width: 1)
            MacAgentsView(root: root, islands: islands)
          }
          .tint(Theme.Accent.fill)
          .environment(\.replyImageStore, root.replyImages)
          .environment(\.artifactStore, root.artifacts)
          .frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(origin: .zero, size: size)
        let window = Self.standaloneWindow(
          contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless()
        // A sidebar row selected in a window of an inactive app is drawn as the unemphasized selection (a black pill in the headless
        // window, with the row's own ink on it): the demo's pictures show the app as the owner sees it, active.
        if isDemo {
          NSApp.activate()
          window.makeKeyAndOrderFront(nil)
        }
        // The pins sit in a scroll view, which reports nothing is on screen in a window the host does not show, and reports it again
        // on every layout change: a pin with no place in the budget stays an empty frame. They are held on screen, their pages load
        // and render in their own process, and `write` snapshots them.
        // A demo run holds nothing: the budget decides, as it does for the owner.
        if !isDemo {
          for pin in root.agents.visiblePins {
            islands.hold("pin/\(pin.key)-\(Int(pin.updatedAt.timeIntervalSince1970))")
          }
        }
        try? await Task.sleep(for: .seconds(6))
        await write(window, as: "\(name)\(suffix)", chrome: false)
        window.close()
      }
    }

    /// The ask panel in each of its states: the real floating panel, and one without a connection in a window of ours.
    private func writeAskPanel() async {
      root.dismissQuickAnswer()
      let ask = root.askPanel
      func picture(_ name: String) async {
        try? await Task.sleep(for: .seconds(1))
        await write(windowTitled: AskPanelController.title, as: name, chrome: false)
      }
      ask.open()
      await picture("ask-empty")
      // l10n:ignore sample text typed into the field
      ask.model.composer.text = "Which reviews are still open?"
      ask.model.switchChat()
      await picture("ask-continue")
      ask.model.switchChat()
      await ask.model.send()
      for _ in 0..<300 where !isStreaming(ask.model.answer) { try? await Task.sleep(for: .milliseconds(15)) }
      try? await Task.sleep(for: .milliseconds(60))
      await write(windowTitled: AskPanelController.title, as: "ask-busy", chrome: false)
      for _ in 0..<100 where ask.model.state != .answered { try? await Task.sleep(for: .milliseconds(100)) }
      // In fresh hosts: the panel keeps the appearance it was first drawn in, as the popover does.
      await writeHosted(as: "ask-answered", size: nil) { AskPanelView(model: ask.model) }
      root.queuedNoteDuration = .seconds(60)
      await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
      // l10n:ignore sample text typed into the field
      ask.model.composer.text = "Remind me of the open reviews tomorrow."
      await ask.model.send()
      await picture("ask-queued")
      await root.fakeAPI?.enqueueFailure(
        // l10n:ignore sample reason of a refusal
        .server(status: 400, body: ErrorBody(error: .badRequest, message: "text is not acceptable")),
        for: .createTextMemo)
      // l10n:ignore sample text typed into the field
      ask.model.composer.text = "Summarize the last release."
      await ask.model.send()
      await picture("ask-failed")
      ask.close()
      ask.model.composer.text = ""

      let hosting = NSHostingView(rootView: AskPanelView(model: AskPanelModel(root: root, isSetUp: { false })))
      hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
      let window = Self.standaloneWindow(
        contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = hosting
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      await write(window, as: "ask-not-set-up", chrome: false)
      window.close()
    }

    private func isStreaming(_ answer: MacMemoDetailModel?) -> Bool {
      answer?.turns.contains { if case .streaming = $0.content { true } else { false } } ?? false
    }

    /// Each Settings tab, the connection form filled in and probed so the result line is in the picture.
    private func writeSettings() async {
      root.connectionForm.urlText = "https://iris.example.com"
      root.connectionForm.tokenText = "token"
      root.showSettings(source: "snapshot")
      try? await Task.sleep(for: .seconds(2))
      root.connectionTest.test(urlText: root.connectionForm.urlText, tokenText: root.connectionForm.tokenText)
      await root.connectionTest.settled()
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-connection")
      await writeSettingsWindowDark(as: "settings-connection-dark")
      await writeKeychainUnreadable()
      root.settingsTab = .models
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-models")
      await writeSettingsWindowDark(as: "settings-models-dark")
      root.settingsTab = .recording
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-recording")
      await writeSettingsWindowDark(as: "settings-recording-dark")
      await writeSpeechModelStates()
      root.settingsTab = .general
      updateEngine?.status = .upToDate
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-general")
      await writeSettingsWindowDark(as: "settings-general-dark")
      await setLoginItem(true)
      await writeSettingsWindow(as: "settings-general-approval")
      await setLoginItem(false)
      updateEngine?.status = .available(version: "0.3.2", build: "820")
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-general-update")
    }

    /// The fake login item changes as from System Settings, and the row reads it when the app becomes active.
    private func setLoginItem(_ enabled: Bool) async {
      _ = try? root.loginItem?.setEnabled(enabled)
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      try? await Task.sleep(for: .seconds(1))
    }

    /// The Recording tab's other states of the speech model (`settings-recording` shows the missing one).
    private func writeSpeechModelStates() async {
      let model = root.speechModel
      guard let fake = model.status as? FakeSpeechModelStatus else { return }
      func picture(_ name: String) async {
        try? await Task.sleep(for: .seconds(1))
        await writeSettingsWindow(as: "settings-recording-\(name)")
      }
      model.startDownload()
      var tries = 0
      while tries < 100, !(await fake.isWaiting) {
        tries += 1
        try? await Task.sleep(for: .milliseconds(20))
      }
      await fake.advance(to: 0.4)
      await picture("downloading")
      await fake.finish(
        failure: String(localized: "The Internet connection appears to be offline.", comment: "Sample failure"))
      await model.settled()
      await picture("failed")
      for (state, name) in [(SpeechModelState.installed, "ready"), (.unsupported, "unsupported")] {
        await fake.set(state)
        await model.refresh()
        await picture(name)
      }
      await fake.set(.missing)
      await model.refresh()
    }

    /// A locked Keychain: the connection tab and the sidebar say so, with Try Again.
    private func writeKeychainUnreadable() async {
      guard let store = root.connection.store as? InMemoryCredentialStore else { return }
      store.fail(KeychainError(status: errSecInteractionNotAllowed))
      root.connection.retry()
      try? await Task.sleep(for: .seconds(1))
      await writeSettingsWindow(as: "settings-connection-unreadable")
      await writeSidebar(as: "sidebar-unreadable")
      store.fail(nil)
      root.connection.retry()
    }

    private func writeOnboarding() async {
      root.connectionTest.test(urlText: root.connectionForm.urlText, tokenText: root.connectionForm.tokenText)
      root.showOnboarding(source: "snapshot")
      try? await Task.sleep(for: .seconds(2))
      await root.connectionTest.settled()
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: Self.onboardingTitle, as: "onboarding")
    }

    /// The real floating panel while a take records: the hotkey's path (`toggle`), a scripted level, the panel's own window.
    private func writeRecordingPanel(as name: String = "recording") async {
      root.recording.toggle()
      await root.recording.settled()
      for level in Self.levels {
        root.fakeTake?.level(level)
        try? await Task.sleep(for: .milliseconds(40))
      }
      try? await Task.sleep(for: .seconds(1.5))
      await write(windowTitled: RecordingPanelController.title, as: name, chrome: false)
      if name == "recording" {
        await writeDark(windowTitled: RecordingPanelController.title, as: "recording-dark", chrome: false)
      }
      root.recording.cancel()
      await root.recording.settled()
    }

    /// The message a refused microphone leaves in the panel, rendered in a window of its own.
    private func writeRefusedPanel() async {
      let model = RecordingPanelModel(
        engine: FakeTakeEngine(), permission: FakeMicrophonePermission(.denied), isConfigured: { true })
      model.toggle()
      await model.settled()
      let hosting = NSHostingView(rootView: RecordingPanelView(model: model).padding(20))
      hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
      let window = Self.standaloneWindow(
        contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.title = "Iris refused snapshot"
      window.contentView = hosting
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: "Iris refused snapshot", as: "recording-refused", chrome: false)
      window.close()
    }

    /// A take on a Mac without a model for the language: the panel has no row of words.
    private func writePanelWithoutPreview() async {
      let model = RecordingPanelModel(
        engine: FakeTakeEngine(), permission: FakeMicrophonePermission(), isConfigured: { true })
      model.toggle()
      await model.settled()
      let hosting = NSHostingView(rootView: RecordingPanelView(model: model).padding(20))
      hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
      let window = Self.standaloneWindow(
        contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.title = "Iris silent snapshot"
      window.contentView = hosting
      window.orderFrontRegardless()
      try? await Task.sleep(for: .seconds(1))
      await write(windowTitled: "Iris silent snapshot", as: "recording-nopreview", chrome: false)
      window.close()
      model.cancel()
      await model.settled()
    }

    /// A speaking voice: quiet, a phrase, a pause, a louder phrase.
    private static let levels: [Float] =
      (0..<60).map { index in
        let phrase = index < 28 || index > 34 ? Float(0.25 + 0.55 * abs(sin(Double(index) * 0.55))) : 0.06
        return phrase
      }

    // MARK: Writing

    /// The Settings window carries the selected tab's name as its title, so it is found by being the Settings scene's window.
    private func writeSettingsWindowDark(as name: String) async {
      guard let window = settingsWindow() else { return }
      await writeDark(window, as: name)
    }

    private func settingsWindow() -> NSWindow? {
      let titles = [
        String(localized: "Connection", comment: "Settings tab"),
        String(localized: "Recording", comment: "Settings tab"),
        String(localized: "General", comment: "Settings tab"),
        String(localized: "Models", comment: "Settings tab and section"),
      ]
      let window = NSApp.windows.first(where: { titles.contains($0.title) && $0.isVisible })
      if window == nil { Self.logger.error("no visible Settings window: \(describeWindows(), privacy: .public)") }
      return window
    }

    private func writeSettingsWindow(as name: String) async {
      guard let window = settingsWindow() else { return }
      await writeLight(window, as: name)
    }

    /// The same window forced to the light appearance (a host in dark mode would draw its own, so the light picture is not left to it).
    private func writeLight(windowTitled title: String, as name: String) async {
      guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else { return }
      await writeLight(window, as: name)
    }

    private func writeLight(_ window: NSWindow, as name: String) async {
      await write(window, as: name, appearance: .aqua)
    }

    /// A scene window's picture in one appearance, switched on the app: a change of the window's own appearance is not redrawn into the
    /// window server's picture of a SwiftUI scene window, so the light and the dark picture come out the same.
    private func write(_ window: NSWindow, as name: String, appearance: NSAppearance.Name, chrome: Bool = true) async {
      let before = NSApp.appearance
      NSApp.appearance = NSAppearance(named: appearance)
      try? await Task.sleep(for: .seconds(2))
      await write(window, as: name, chrome: chrome)
      NSApp.appearance = before
      try? await Task.sleep(for: .milliseconds(500))
    }

    /// The same window in the dark appearance (the system's stays as it was).
    private func writeDark(windowTitled title: String, as name: String, chrome: Bool = true) async {
      guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else { return }
      await writeDark(window, as: name, chrome: chrome)
    }

    private func writeDark(_ window: NSWindow, as name: String, chrome: Bool = true) async {
      await write(window, as: name, appearance: .darkAqua, chrome: chrome)
    }

    /// The widest scroll view of the main window is the conversation (the sidebar and the list are narrower).
    private func scrollConversationToTop() {
      func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
      }
      guard
        let content = NSApp.windows.first(where: { $0.title == Self.mainTitle && $0.isVisible })?.contentView,
        let conversation = scrollViews(in: content).max(by: { $0.frame.width < $1.frame.width })
      else { return Self.logger.error("no conversation to scroll") }
      conversation.contentView.scroll(to: NSPoint(x: 0, y: -conversation.contentInsets.top))
      conversation.reflectScrolledClipView(conversation.contentView)
    }

    private func resize(windowTitled title: String, width: CGFloat, height: CGFloat) {
      guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else { return }
      window.setContentSize(NSSize(width: width, height: height))
      window.center()
    }

    private func write(windowTitled title: String, as name: String, chrome: Bool = true) async {
      guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else {
        Self.logger.error(
          "no visible window titled \(title, privacy: .public); windows: \(describeWindows(), privacy: .public)")
        return
      }
      await write(window, as: name, chrome: chrome)
    }

    /// `chrome`: the whole window as the window server draws it (title bar, toolbar, materials), else the content view alone. A host with
    /// no display often has the window server answer with one colour for a scene window: the content view is drawn instead then, so a
    /// picture is never a blank. Web content (pins, artifact cards) is out of process: a bitmap holds none of it, and a host with no GPU
    /// composites none of it either, so each web view's own snapshot is laid in for the picture (`overlayWebContent`).
    func write(_ window: NSWindow, as name: String, chrome: Bool = true, sheet: Bool = false) async {
      if isDemo { try? await Task.sleep(for: .seconds(4)) }
      let web = await overlayWebContent(in: window)
      let rep = capture(window, as: name, chrome: chrome, sheet: sheet)
      if isDemo { await inspectIslands(in: window, webProblems: web.problems, as: name) }
      for overlay in web.overlays { overlay.removeFromSuperview() }
      let occluded = !window.occlusionState.contains(.visible)
      Self.logger.notice(
        """
        \(name, privacy: .public) from \(window.title, privacy: .public): \(window.frame.debugDescription, privacy: .public) \
        occluded=\(occluded, privacy: .public) onScreen=\(window.screen != nil, privacy: .public)
        """)
      guard let png = rep?.representation(using: .png, properties: [:]) else {
        Self.logger.error("\(name, privacy: .public) not encoded as PNG")
        return
      }
      do {
        try png.write(to: directory.appending(path: "\(name).png"))
      } catch {
        Self.logger.error("\(name, privacy: .public) not written: \(String(describing: error), privacy: .public)")
      }
    }

    /// The window as a bitmap: the window server's picture, else the content view drawn.
    private func capture(_ window: NSWindow, as name: String, chrome: Bool, sheet: Bool) -> NSBitmapImageRep? {
      // A window behind another one is not composited: it is brought forward for its picture.
      if !sheet, window.sheetParent == nil { window.orderFrontRegardless() }
      window.displayIfNeeded()
      if chrome || isDemo, let image = MacWindowCapture.windowImage(window, includingSheet: sheet) {
        let candidate = NSBitmapImageRep(cgImage: image)
        if !candidate.isSingleColor { return candidate }
        Self.logger.notice("\(name, privacy: .public): the window server's picture is one colour, drawing the view")
      }
      return MacWindowCapture.contentBitmap(of: window)
    }

    /// A demo picture shows content or the run says it did not: no page may be blank where the window shows it (`webProblems`, from
    /// the web views' own snapshots), every island must have reported a height of a pixel or more, and `diagnostics-<name>.txt`
    /// records what each page holds (the sizes it measured, its charts) next to what the host holds for it.
    private func inspectIslands(in window: NSWindow, webProblems: [String], as name: String) async {
      var lines: [String] = [
        "window \(window.title.isEmpty ? "-" : window.title) visible=\(window.isVisible) key=\(window.isKeyWindow) "
          + "occlusionVisible=\(window.occlusionState.contains(.visible)) onScreen=\(window.screen != nil) "
          + "appActive=\(NSApp.isActive) level=\(window.level.rawValue) alpha=\(window.alphaValue)"
      ]
      if let content = window.contentView {
        for web in Self.webViews(in: content) {
          let shown = web.convert(Self.shownRect(of: web), to: nil)
          let script = "document.body ? document.body.innerText.trim().length : -1"
          let text = (try? await web.evaluateJavaScript(script)) as? Int ?? -2
          lines.append(
            "web view \(web.convert(web.bounds, to: nil).debugDescription) shown=\(shown.debugDescription) "
              + "loading=\(web.isLoading) flipped=\(web.isFlipped) bounds=\(web.bounds.debugDescription) "
              + "shownInView=\(Self.shownRect(of: web).debugDescription) text=\(text)")
        }
      }
      for problem in webProblems { problems.add("\(name): \(problem)") }
      for status in ArtifactIslandLedger.statuses() {
        lines.append("island \(status)")
        if let problem = status.problem(grace: 8) { problems.add("\(name): island \(status.id) \(problem)") }
      }
      lines += ArtifactIslandLedger.budgetSummaries()
      lines += await ArtifactIslandLedger.probe()
      let text = lines.joined(separator: "\n") + "\n"
      // swiftlint:disable:next silent_write - snapshot tooling: a missing report file fails the run that reads it
      try? text.write(to: directory.appending(path: "diagnostics-\(name).txt"), atomically: true, encoding: .utf8)
    }

    /// A window of ours for a picture. It is not released when closed: under ARC the default (released on close) frees it a second time
    /// and the run dies with a segmentation fault in AppKit's window animation when the next one is made.
    private static func standaloneWindow(
      contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool
    ) -> NSWindow {
      let window = KeyableWindow(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
      window.isReleasedWhenClosed = false
      return window
    }

    private func describeWindows() -> String {
      NSApp.windows.map {
        "\($0.title.isEmpty ? "-" : $0.title) visible=\($0.isVisible) \($0.frame.size.debugDescription)"
      }.joined(separator: ", ")
    }
  }

  /// The problems a run found, in the order it found them.
  private final class ProblemLog {
    private(set) var lines: [String] = []
    func add(_ line: String) {
      Logger(subsystem: "com.jkrumm.iris", category: "snapshot").error("\(line, privacy: .public)")
      lines.append(line)
    }
  }
#endif
