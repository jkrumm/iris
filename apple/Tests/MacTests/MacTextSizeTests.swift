import AppKit
import IrisCore
import IrisUI
import SwiftUI
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac text size")
struct MacTextSizeTests {
  private func makeRoot() -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster())
  }

  private func height(_ view: some View, scale: CGFloat) -> CGFloat {
    NSHostingView(rootView: view.frame(width: 320).environment(\.macTextScale, scale)).fittingSize.height
  }

  /// The answer hosted at one text size in a window of its own. Textual parses in an `onChange`, so the first layout is empty.
  private func window(_ view: some View, scale: CGFloat) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 800), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view.frame(width: 320).environment(\.macTextScale, scale))
    return window
  }

  private func parsedHeight(_ window: NSWindow) -> CGFloat {
    window.contentView?.layoutSubtreeIfNeeded()
    return window.contentView?.fittingSize.height ?? 0
  }

  @Test("a list row and an answer are taller at the last step than at the system's size")
  func taller() async throws {
    let root = makeRoot()
    root.begin()
    if let api = root.fakeAPI { await SampleData.seed(api) }
    root.windowDidAppear()
    await root.windowHistory.load()
    let memo = try #require(root.windowHistory.memos.first)
    let largest = try #require(MacTextScale.steps.last)
    let row = MacMemoListRow(root: root, memo: memo)
    #expect(height(row, scale: largest) > height(row, scale: 1))
    let answer = MessageContentView(
      markdown: "A first paragraph of the answer.\n\n- one\n- two\n\n```\nlet code = 1\n```", textRole: .footnote)
    let standard = window(answer, scale: 1)
    let biggest = window(answer, scale: largest)
    // Two paragraphs, a list and a code block are over 100 points once both are parsed.
    #expect(await eventually { parsedHeight(standard) > 100 && parsedHeight(biggest) > parsedHeight(standard) })
  }

  @Test("the chosen step is there after a second start")
  func kept() throws {
    let suite = "MacTextSizeTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = MacTextSize(defaults: defaults)
    #expect(first.step == MacTextScale.standardStep && first.scale == 1)
    first.set(3)
    #expect(MacTextSize(defaults: defaults).step == 3)
  }

  @Test("Bigger and Smaller stop at their ends, Actual Size goes back")
  func ends() {
    let root = makeRoot()
    // The entries are on only with the main window open.
    root.windowDidAppear()
    for _ in MacTextScale.steps { root.perform(.biggerText) }
    #expect(root.textSize.step == MacTextScale.steps.count - 1)
    var state = MacCommandState(isWindowOpen: true, textStep: root.textSize.step)
    #expect(!MacCommand.biggerText.isEnabled(in: state) && MacCommand.smallerText.isEnabled(in: state))
    root.perform(.actualTextSize)
    #expect(root.textSize.step == MacTextScale.standardStep)
    for _ in MacTextScale.steps { root.perform(.smallerText) }
    state.textStep = root.textSize.step
    #expect(state.textStep == 0)
    #expect(!MacCommand.smallerText.isEnabled(in: state) && MacCommand.biggerText.isEnabled(in: state))
  }
}
