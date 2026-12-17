import AppKit
import IrisUI
import SwiftUI

/// What a Mac control's tooltip says: a title, one sentence, the key that does the same, and, while the control is disabled, why.
/// The same text is the control's accessibility help, so the tooltip and VoiceOver never drift apart.
struct MacTip: Equatable {
  let title: String
  let sentence: String
  /// The key as it is typed ("⌘N"); nil when the control has none.
  var shortcut: String?
  /// Set while the control is disabled: it replaces the sentence, because "what it does" is not what the reader needs then.
  var disabledBecause: String?

  init(_ title: String, _ sentence: String, shortcut: String? = nil, disabledBecause: String? = nil) {
    self.title = title
    self.sentence = sentence
    self.shortcut = shortcut
    self.disabledBecause = disabledBecause
  }

  /// The line under the title.
  var explanation: String { disabledBecause ?? sentence }

  /// What VoiceOver reads after the label: the line under the title, and the key, which the keycap hides from it.
  var accessibilityHint: String {
    guard let shortcut else { return explanation }
    return explanation.isEmpty ? shortcut : "\(explanation) (\(shortcut))"
  }
}

// MARK: - The tooltip

/// The tooltip's face in Basalt surface colours: the title in semibold, the sentence under it, the key as a keycap at the right. At
/// most ``maxWidth`` wide; a longer sentence wraps.
struct MacTooltipView: View {
  static let maxWidth: CGFloat = 260
  let tip: MacTip

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Spacing.sm) {
      VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
        Text(verbatim: tip.title)
          .macFont(.body, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
        if !tip.explanation.isEmpty {
          Text(verbatim: tip.explanation)
            .macFont(.caption)
            .foregroundStyle(Theme.Ink.secondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      if let shortcut = tip.shortcut {
        Text(verbatim: shortcut)
          .macFont(.caption, weight: .medium)
          .foregroundStyle(Theme.Ink.secondary)
          .padding(.horizontal, Theme.Spacing.snug)
          .padding(.vertical, Theme.Spacing.hair)
          .background(Theme.Surface.subtle, in: .rect(cornerRadius: Theme.Radius.fine))
          .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.fine).strokeBorder(Theme.Surface.border, lineWidth: 0.5)
          }
          .fixedSize()
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, Theme.Spacing.md)
    .padding(.vertical, Theme.Spacing.sm)
    // The ideal width is the cap: a long sentence wraps at it, a short one keeps its own width.
    .frame(idealWidth: Self.maxWidth, maxWidth: Self.maxWidth, alignment: .leading)
    .background(Theme.Surface.elevated, in: .rect(cornerRadius: Theme.Radius.control))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.Surface.border, lineWidth: 0.5) }
    .fixedSize()
  }
}

/// Where the tooltip goes: centred under the control, above it when there is no room below, never outside the screen's visible frame.
/// Screen coordinates: y grows upwards.
enum MacTipPlacement {
  static let gap: CGFloat = 6
  static let margin: CGFloat = 8

  static func frame(anchor: CGRect, size: CGSize, visible: CGRect) -> CGRect {
    let x = min(max(anchor.midX - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
    var y = anchor.minY - gap - size.height
    if y < visible.minY + margin { y = anchor.maxY + gap }
    y = min(y, visible.maxY - size.height - margin)
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }
}

// MARK: - When it shows

/// The control a tooltip points at, in screen coordinates and the window it sits in.
struct MacTipAnchor {
  var rect: CGRect
  weak var window: NSWindow?
}

typealias MacTipCancel = @MainActor () -> Void

/// What the coordinator needs from the screen: a clock, a timer, the panel and the input that closes it. The AppKit adapter is
/// ``MacTipPanelStage``; the tests drive the coordinator through a fake one.
@MainActor protocol MacTipStage: AnyObject {
  var now: Date { get }
  func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> MacTipCancel
  /// Shows `tip` at `anchor`, or moves the tooltip that is already up. `fadingIn` is false when one was open a moment ago.
  func present(_ tip: MacTip, at anchor: MacTipAnchor, fadingIn: Bool)
  func remove()
  /// Calls `onInput` on a click, a scroll, a key or the app losing the front, until the returned closure runs.
  func watchInput(_ onInput: @escaping @MainActor () -> Void) -> MacTipCancel
}

/// The one authority on which tooltip is up: there is one pointer, so one tooltip across the window, the popover and the recording
/// panel. A tooltip appears ``delay`` after the pointer rests on a control; while one is open, or one closed less than
/// ``neighbourGrace`` ago, the next control's appears at once. A click, a scroll, a key or the app leaving the front closes it, and
/// it does not come back until the pointer leaves and enters again. Keyboard focus shows it at once.
@MainActor final class MacTipCoordinator {
  static let delay: TimeInterval = 0.4
  static let neighbourGrace: TimeInterval = 0.3
  static let shared = MacTipCoordinator(stage: MacTipPanelStage())

  /// One control's tip and where it is, read when the tooltip is about to show (a toolbar item can move).
  struct Target {
    let tip: MacTip
    let anchor: () -> MacTipAnchor?
  }

  private let stage: any MacTipStage
  private var pendingID: UUID?
  private var cancelPending: MacTipCancel?
  private var stopWatching: MacTipCancel?
  private var closedAt: Date?
  private(set) var shownID: UUID?

  init(stage: any MacTipStage) { self.stage = stage }

  /// The pointer entered (`inside`) or left the control `id`.
  func pointer(_ id: UUID, inside: Bool, target: Target) {
    if inside { arrive(id, target, instantly: false) } else { leave(id) }
  }

  /// The control `id` took or lost the keyboard focus.
  func focus(_ id: UUID, focused: Bool, target: Target) {
    if focused { arrive(id, target, instantly: true) } else { leave(id) }
  }

  /// The text of the control `id` changed while its tooltip is up.
  func refresh(_ id: UUID, target: Target) {
    guard shownID == id, let anchor = target.anchor() else { return }
    stage.present(target.tip, at: anchor, fadingIn: false)
  }

  /// The control `id` is gone, or the pointer or focus left it.
  func leave(_ id: UUID) {
    if pendingID == id { clearPending() }
    if shownID == id {
      shownID = nil
      closedAt = stage.now
      stage.remove()
    }
    stopWatchingIfIdle()
  }

  /// A click, a scroll, a key: nothing is up and nothing is coming until a control is entered again.
  func dismiss() {
    clearPending()
    if shownID != nil {
      shownID = nil
      stage.remove()
    }
    closedAt = nil
    stopWatchingIfIdle()
  }

  private func arrive(_ id: UUID, _ target: Target, instantly: Bool) {
    guard shownID != id else { return }
    clearPending()
    if stopWatching == nil { stopWatching = stage.watchInput { [weak self] in self?.dismiss() } }
    let neighbour = shownID != nil || recentlyClosed
    if instantly || neighbour {
      show(id, target, fadingIn: !neighbour)
      return
    }
    pendingID = id
    cancelPending = stage.schedule(after: Self.delay) { [weak self] in self?.show(id, target, fadingIn: true) }
  }

  private var recentlyClosed: Bool {
    guard let closedAt else { return false }
    return stage.now.timeIntervalSince(closedAt) < Self.neighbourGrace
  }

  private func show(_ id: UUID, _ target: Target, fadingIn: Bool) {
    clearPending()
    guard let anchor = target.anchor() else {
      stopWatchingIfIdle()
      return
    }
    shownID = id
    stage.present(target.tip, at: anchor, fadingIn: fadingIn)
  }

  private func clearPending() {
    cancelPending?()
    cancelPending = nil
    pendingID = nil
  }

  private func stopWatchingIfIdle() {
    guard pendingID == nil, shownID == nil else { return }
    stopWatching?()
    stopWatching = nil
  }
}

// MARK: - The panel

/// The AppKit side: the tooltip is a borderless child panel of the control's own window, so the window toolbar, a list or the popover
/// cannot clip it, and it never takes the mouse or the keyboard. It fades in over ``fadeIn`` seconds unless Reduce Motion is on.
@MainActor final class MacTipPanelStage: MacTipStage {
  static let fadeIn: TimeInterval = 0.12
  static let fadeOut: TimeInterval = 0.08

  private var panel: NSPanel?
  private var host: NSHostingView<MacTooltipView>?
  private weak var parent: NSWindow?
  private var removal: Task<Void, Never>?

  var now: Date { Date() }

  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> MacTipCancel {
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      work()
    }
    return { task.cancel() }
  }

  func present(_ tip: MacTip, at anchor: MacTipAnchor, fadingIn: Bool) {
    guard let window = anchor.window else { return }
    removal?.cancel()
    removal = nil
    let panel = panel ?? makePanel()
    self.panel = panel
    let view = MacTooltipView(tip: tip)
    let host: NSHostingView<MacTooltipView>
    if let existing = self.host {
      existing.rootView = view
      host = existing
    } else {
      host = NSHostingView(rootView: view)
      panel.contentView = host
      self.host = host
    }
    host.layoutSubtreeIfNeeded()
    let size = host.fittingSize
    if parent !== window {
      parent?.removeChildWindow(panel)
      window.addChildWindow(panel, ordered: .above)
      parent = window
    }
    panel.appearance = window.effectiveAppearance
    let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
    panel.setFrame(MacTipPlacement.frame(anchor: anchor.rect, size: size, visible: visible), display: true)
    let fades = fadingIn && !panel.isVisible && !reduceMotion
    // A zero-length group also stops a fade-out still running from a tooltip that just closed.
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      panel.animator().alphaValue = fades ? 0 : 1
    }
    panel.orderFront(nil)
    guard fades else { return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Self.fadeIn
      panel.animator().alphaValue = 1
    }
  }

  func remove() {
    guard let panel, panel.isVisible else { return }
    removal?.cancel()
    guard !reduceMotion else {
      detach(panel)
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Self.fadeOut
      panel.animator().alphaValue = 0
    }
    removal = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Self.fadeOut))
      guard !Task.isCancelled, let self else { return }
      self.detach(panel)
    }
  }

  func watchInput(_ onInput: @escaping @MainActor () -> Void) -> MacTipCancel {
    let watch = InputWatch()
    watch.monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
    ) { event in
      MainActor.assumeIsolated { onInput() }
      return event
    }
    watch.observer = NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { onInput() }
    }
    return { watch.stop() }
  }

  /// The two registrations of one watch, so the closure that ends it holds one main-actor object.
  private final class InputWatch {
    var monitor: Any?
    var observer: (any NSObjectProtocol)?

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      if let observer { NotificationCenter.default.removeObserver(observer) }
      monitor = nil
      observer = nil
    }
  }

  private func detach(_ panel: NSPanel) {
    parent?.removeChildWindow(panel)
    parent = nil
    panel.orderOut(nil)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.animationBehavior = .none
    panel.collectionBehavior = [.transient, .ignoresCycle]
    return panel
  }
}

// MARK: - The modifier

/// Where a control is on screen: a transparent view behind it, read when its tooltip is about to show.
@MainActor final class MacTipProbe {
  weak var view: NSView?

  func anchor() -> MacTipAnchor? {
    guard let view, let window = view.window else { return nil }
    return MacTipAnchor(rect: window.convertToScreen(view.convert(view.bounds, to: nil)), window: window)
  }
}

private struct MacTipProbeView: NSViewRepresentable {
  let probe: MacTipProbe

  func makeNSView(context: Context) -> NSView {
    let view = ProbeView()
    probe.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) { probe.view = view }

  private final class ProbeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

private struct MacTipModifier: ViewModifier {
  let tip: MacTip?
  @State private var id = UUID()
  @State private var probe = MacTipProbe()
  @FocusState private var focused: Bool

  private var target: MacTipCoordinator.Target? {
    tip.map { MacTipCoordinator.Target(tip: $0, anchor: { [probe] in probe.anchor() }) }
  }

  func body(content: Content) -> some View {
    let coordinator = MacTipCoordinator.shared
    content
      .background(MacTipProbeView(probe: probe))
      .focused($focused)
      .onHover { inside in
        guard let target else { return }
        coordinator.pointer(id, inside: inside, target: target)
      }
      .onChange(of: focused) {
        guard let target else { return }
        coordinator.focus(id, focused: focused, target: target)
      }
      .onChange(of: tip) {
        guard let target else {
          coordinator.leave(id)
          return
        }
        coordinator.refresh(id, target: target)
      }
      .onDisappear { coordinator.leave(id) }
      .accessibilityHint(Text(verbatim: tip?.accessibilityHint ?? ""))
  }
}

extension View {
  /// The rich tooltip of a Mac control. It replaces `.help` on the control, never both, and its sentence (with the key) is the
  /// accessibility hint. A nil tip shows nothing: a label with no more to say than itself.
  func macTip(_ tip: MacTip?) -> some View { modifier(MacTipModifier(tip: tip)) }
}
