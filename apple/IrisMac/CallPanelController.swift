import AppKit
import IrisUI
import SwiftUI

/// Owns the call's floating `NSPanel` and shows it while a call runs or has something to say. It stays over other apps and
/// never makes Iris the active app, so the main window and everything else can be used while talking.
@MainActor
final class CallPanelController {
  static let title = "Iris call"

  private let model: CallModel
  private(set) var panel: NSPanel?

  init(model: CallModel) {
    self.model = model
    follow()
  }

  private func follow() {
    let isNeeded = withObservationTracking {
      model.isActive || model.failure != nil
    } onChange: { [weak self] in
      // Told before the value changes: read it in the next turn of the main actor.
      Task { @MainActor in self?.follow() }
    }
    if isNeeded { show() } else { panel?.orderOut(nil) }
  }

  private func show() {
    let panel = panel ?? makePanel()
    self.panel = panel
    guard !panel.isVisible else { return }
    place(panel, size: panel.contentView?.fittingSize ?? .zero)
    panel.orderFrontRegardless()
  }

  private func makePanel() -> NSPanel {
    let view = CallPanelView(model: model) { [weak self] size in
      guard let self, let panel = self.panel, panel.isVisible else { return }
      self.resize(panel, to: size)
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
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    return panel
  }

  /// Top right under the menu bar: a call is long, and the top centre is where the recording and ask panels open.
  private func place(_ panel: NSPanel, size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    panel.setContentSize(size)
    guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    let frame = screen.visibleFrame
    panel.setFrameOrigin(
      NSPoint(x: frame.maxX - size.width - Theme.Spacing.xl, y: frame.maxY - size.height - Theme.Spacing.xl))
  }

  /// The top edge stays where the panel is, also where it was dragged.
  private func resize(_ panel: NSPanel, to size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let top = panel.frame.maxY
    panel.setContentSize(size)
    panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
  }
}
