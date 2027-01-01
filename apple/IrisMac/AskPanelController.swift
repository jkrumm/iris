import AppKit
import IrisUI
import SwiftUI

/// Shows the ask panel over whatever app is in front. The panel takes the keyboard when it opens, but Iris never becomes the active
/// app (`NonActivatingPanel`), so the app before has the keyboard again as soon as the panel is gone.
@MainActor
final class AskPanelController {
  static let title = "Iris ask"

  let model: AskPanelModel
  private let root: MacCompositionRoot
  private(set) var panel: NSPanel?

  init(root: MacCompositionRoot) {
    self.root = root
    model = AskPanelModel(root: root)
    model.onClose = { [weak self] in self?.close() }
    root.recordingPanel.onPlaced = { [weak self] in self?.follow() }
  }

  var isVisible: Bool { panel?.isVisible ?? false }

  /// The answer of `memoID` is on screen here, so it needs no banner.
  func isShowing(memoID: String) -> Bool { isVisible && model.answer?.memoID == memoID }

  /// The global key.
  func toggle() {
    if isVisible { close() } else { open() }
  }

  func open() {
    model.willOpen()
    let panel = panel ?? makePanel()
    self.panel = panel
    place(panel, size: panel.contentView?.fittingSize ?? .zero)
    panel.makeKeyAndOrderFront(nil)
    // An app that is not active may keep its windows behind the front app's.
    panel.orderFrontRegardless()
    root.logAskPanel("open")
  }

  /// The text stays with its composer and a running answer goes on.
  func close() {
    guard isVisible else { return }
    panel?.orderOut(nil)
    root.logAskPanel("close")
  }

  /// The recording panel appeared, went or grew.
  private func follow() {
    guard let panel, panel.isVisible else { return }
    place(panel, size: panel.frame.size)
  }

  private func makePanel() -> NSPanel {
    let view = ScaledAskPanel(textSize: root.textSize, model: model) { [weak self] size in
      guard let self, let panel = self.panel, panel.isVisible else { return }
      self.place(panel, size: size)
    }
    let hosting = NSHostingView(rootView: view)
    hosting.sizingOptions = [.intrinsicContentSize]
    let panel = NonActivatingPanel(
      contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.title = Self.title
    panel.contentView = hosting
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    return panel
  }

  /// Top centre under the menu bar, or under the recording panel while that shows. The top edge stays as the answer grows.
  private func place(_ panel: NSPanel, size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    panel.setContentSize(size)
    let recording = root.recordingPanel.panel.flatMap { $0.isVisible ? $0 : nil }
    guard let screen = recording?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
    let frame = screen.visibleFrame
    let top = recording.map { $0.frame.minY - Theme.Spacing.sm } ?? frame.maxY - Theme.Spacing.xl
    panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: top - size.height))
  }
}

/// The ask panel at the main window's text size.
private struct ScaledAskPanel: View {
  let textSize: MacTextSize
  let model: AskPanelModel
  let onSize: (CGSize) -> Void

  var body: some View {
    AskPanelView(model: model, onResize: onSize).environment(\.macTextScale, textSize.scale)
  }
}
