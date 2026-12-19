#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// A conversation-like scroll view with a real island in the middle: scroll events over the island move the scroll view.
  @MainActor
  @Suite(.serialized)
  struct ArtifactScrollPassthroughTests {
    private struct Phases {
      var phase: Int64 = 0
      var momentum: Int64 = 0
    }

    private static let began: Int64 = 1
    private static let changed: Int64 = 2
    private static let ended: Int64 = 4
    /// CGMomentumScrollPhase: continue is 2, end is 3 (the scroll phases above are a different scale).
    private static let momentumContinue: Int64 = 2
    private static let momentumEnd: Int64 = 3

    private static func scroll(dx: Double = 0, dy: Double, _ phases: Phases = Phases()) throws -> NSEvent {
      let cg = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0))
      cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases.phase)
      cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phases.momentum)
      return try #require(NSEvent(cgEvent: cg))
    }

    /// The events the marker handed to a scroll view, and which one.
    @MainActor
    private final class Delivered {
      var events: [NSEvent] = []
      var targets: [NSScrollView] = []
    }

    @MainActor
    private struct Rig {
      let window: NSWindow
      let scrollView: NSScrollView
      let marker: ArtifactScrollMarker
      let delivered: Delivered

      /// A point inside the island, in window coordinates.
      var overIsland: NSPoint { marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil) }
      /// A point inside the scroll view and outside the island.
      var besideIsland: NSPoint { NSPoint(x: 4, y: 4) }
      var offset: CGFloat { scrollView.contentView.bounds.origin.y }
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
      if let match = view as? T { return match }
      for sub in view.subviews { if let match = find(type, in: sub) { return match } }
      return nil
    }

    /// A 400 x 300 window holding a scroll view that is much taller than it: space, an inline island, space.
    private func makeRig() async throws -> Rig {
      _ = NSApplication.shared
      let hosting = NSHostingView(
        rootView: ScrollView {
          VStack(spacing: 0) {
            Color.clear.frame(height: 900)
            ArtifactWebView(entry: .html("<p>An island with nothing of its own to scroll.</p>"), id: "scroll-test")
              .frame(height: 120)
            Color.clear.frame(height: 900)
          }
        })
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.contentView = hosting
      let deadline = ContinuousClock.now + .seconds(120)
      while ContinuousClock.now < deadline {
        hosting.layoutSubtreeIfNeeded()
        if let scrollView = Self.find(NSScrollView.self, in: hosting),
          let marker = Self.find(ArtifactScrollMarker.self, in: hosting)
        {
          // Bring the island into the window's middle: it starts 900 pt down.
          scrollView.contentView.scroll(to: NSPoint(x: 0, y: 800))
          scrollView.reflectScrolledClipView(scrollView.contentView)
          hosting.layoutSubtreeIfNeeded()
          let delivered = Delivered()
          marker.deliver = { event, target in
            delivered.events.append(event)
            delivered.targets.append(target)
            // Stands in for AppKit's own handling, which ignores an event no window made: the offset follows the delta.
            let clip = target.contentView
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y - event.scrollingDeltaY))
            target.reflectScrolledClipView(clip)
          }
          return Rig(window: window, scrollView: scrollView, marker: marker, delivered: delivered)
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      throw Failure.timedOut
    }

    private enum Failure: Error { case timedOut }

    @Test("A vertical wheel over the island scrolls the enclosing scroll view and is consumed")
    func verticalWheelMovesTheConversation() async throws {
      let rig = try await makeRig()
      let before = rig.offset
      let passed = rig.marker.handle(try Self.scroll(dy: -40), at: rig.overIsland)
      #expect(passed == nil)
      #expect(rig.delivered.targets == [rig.scrollView])
      #expect(rig.offset == before + 40)
      #expect(rig.marker.hitTest(rig.overIsland) == nil)
    }

    @Test("A mostly horizontal wheel over the island goes on to the page and leaves the scroll view alone")
    func horizontalWheelStaysInTheIsland() async throws {
      let rig = try await makeRig()
      let before = rig.offset
      let passed = rig.marker.handle(try Self.scroll(dx: -40, dy: 3), at: rig.overIsland)
      #expect(passed != nil)
      #expect(rig.delivered.events.isEmpty)
      #expect(rig.offset == before)
    }

    @Test("A wheel beside the island is not the marker's: it goes on")
    func wheelBesideTheIsland() async throws {
      let rig = try await makeRig()
      let before = rig.offset
      let passed = rig.marker.handle(try Self.scroll(dy: -40), at: rig.besideIsland)
      #expect(passed != nil)
      #expect(rig.delivered.events.isEmpty)
      #expect(rig.offset == before)
    }

    @Test("A gesture keeps its route through its momentum, and the next one chooses again")
    func gestureKeepsItsRoute() async throws {
      let rig = try await makeRig()
      // A vertical swipe: its later events stay with the scroll view even when the pointer has left the island.
      var passed = rig.marker.handle(try Self.scroll(dy: -30, Phases(phase: Self.began)), at: rig.overIsland)
      #expect(passed == nil)
      passed = rig.marker.handle(try Self.scroll(dy: -30, Phases(phase: Self.changed)), at: rig.besideIsland)
      #expect(passed == nil)
      passed = rig.marker.handle(try Self.scroll(dy: -30, Phases(phase: Self.ended)), at: rig.besideIsland)
      #expect(passed == nil)
      passed = rig.marker.handle(
        try Self.scroll(dy: -20, Phases(momentum: Self.momentumContinue)), at: rig.besideIsland)
      #expect(passed == nil)
      passed = rig.marker.handle(try Self.scroll(dy: -1, Phases(momentum: Self.momentumEnd)), at: rig.besideIsland)
      #expect(passed == nil)
      #expect(rig.marker.route == nil)
      // A horizontal swipe started over the island stays with the page, even if it drifts vertical.
      passed = rig.marker.handle(try Self.scroll(dx: -30, dy: 2, Phases(phase: Self.began)), at: rig.overIsland)
      #expect(passed != nil)
      let before = rig.offset
      passed = rig.marker.handle(try Self.scroll(dx: -1, dy: -30, Phases(phase: Self.changed)), at: rig.overIsland)
      #expect(passed != nil)
      #expect(rig.delivered.events.count == 5)
      #expect(rig.offset == before)
    }
  }
#endif
