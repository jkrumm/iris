#if DEBUG
  import AppKit
  import Foundation
  import IrisUI
  import SwiftUI
  import WebKit
  import os

  extension MacSnapshotRun {
    private static let artifactLogger = Logger(subsystem: "com.jkrumm.iris", category: "snapshot")
    private static let islandSettle: Duration = .seconds(4)

    /// The sample reply's cards and the viewer on the sample document, light and dark: the main window's content is swapped like
    /// for the island, and the web content gets time to render.
    func writeArtifactScreens() async {
      let mainTitle = String(localized: "Iris", comment: "Main window title")
      guard let window = NSApp.windows.first(where: { $0.title == mainTitle && $0.isVisible }),
        let original = window.contentView
      else {
        Self.artifactLogger.error("no visible main window for the artifact screens")
        return
      }
      // A fixed size per screen: a scroll view has no ideal width (the window shrank to 278 pt), and the viewer's minimum is 640.
      let screens: [(ArtifactSample, String, NSSize)] = [
        (.cards, "artifact-cards", NSSize(width: 480, height: 640)),
        (.viewer, "artifact-viewer", NSSize(width: 640, height: 560)),
      ]
      for (sample, name, size) in screens {
        let host = NSHostingView(
          rootView: ArtifactSampleScreen(sample: sample, scrolls: false).frame(width: size.width, height: size.height))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
          window.appearance = NSAppearance(named: appearance)
          try? await Task.sleep(for: Self.islandSettle)
          // The content view itself, not the window server's picture: the latter came out blank for the viewer.
          await write(window, as: name + suffix, chrome: false)
        }
      }
      window.contentView = original
      window.appearance = nil
      try? await Task.sleep(for: .seconds(2))
    }

    /// What `overlayWebContent` laid over the window (the caller removes it again) and the pages it found nothing to show for.
    struct WebContent {
      var overlays: [NSImageView] = []
      var problems: [String] = []
    }

    /// Less of a page than this is its padding, which is one colour whatever the page holds.
    private static let judgedHeight: CGFloat = 32

    /// WebKit does not paint into a window it considers occluded (the mini's headless display) and a host with no GPU composites
    /// no web content, so a picture of a window holds nothing of it. The web view's own `takeSnapshot` renders on demand, once the
    /// page has loaded. The snapshot of the whole web view goes into the web view's parent, just above it (the window clips what it shows, `shownRect`): what
    /// covers the web view (a preview's fade, the composer) still covers the snapshot.
    func overlayWebContent(in window: NSWindow) async -> WebContent {
      var result = WebContent()
      guard let content = window.contentView else { return result }
      let webViews = Self.webViews(in: content)
      guard !webViews.isEmpty else { return result }
      var waited = false
      for _ in 0..<100 where webViews.contains(where: { $0.isLoading }) {
        waited = true
        try? await Task.sleep(for: .milliseconds(100))
      }
      // A page that has just loaded has not drawn its chart yet (the demo's `write` has already waited for one that had).
      if isDemo && waited { try? await Task.sleep(for: .seconds(4)) }
      Self.artifactLogger.notice("web views in \(window.title, privacy: .public): \(webViews.count, privacy: .public)")
      for web in webViews {
        let shown = Self.shownRect(of: web)
        guard !shown.isEmpty, let parent = web.superview else { continue }
        // Text the page has not painted yet is a blank picture: wait for the page to show text before the snapshot.
        await Self.awaitText(web)
        // The whole web view is the picture; the blank check judges the band of it that the window shows.
        let configuration = WKSnapshotConfiguration()
        configuration.rect = web.bounds
        var snap = await Self.snapshot(web, configuration)
        // A page that finished loading can still be unpainted on a loaded host: ask again before calling it blank.
        for _ in 0..<3 {
          guard shown.height >= Self.judgedHeight, let current = snap else { break }
          guard Self.isBlankBand(current, shown: shown, in: web.bounds) else { break }
          // WebKit paints nothing into a window it thinks occluded: bring this one to the front before asking again.
          window.orderFrontRegardless()
          try? await Task.sleep(for: .seconds(3))
          snap = await Self.snapshot(web, configuration)
        }
        let place = "the web view shown at \(web.convert(shown, to: nil).debugDescription)"
        guard let picture = snap else {
          Self.artifactLogger.error("a web view gave no snapshot")
          result.problems.append("\(place) gave no snapshot")
          continue
        }
        if shown.height >= Self.judgedHeight, Self.isBlankBand(picture, shown: shown, in: web.bounds) {
          result.problems.append("\(place) is blank in its own snapshot")
        }
        Self.artifactLogger.notice(
          "web view snapshot \(picture.size.width, privacy: .public) x \(picture.size.height, privacy: .public)")
        // The whole page goes over the web view: the window, its scroll views and the clips show the part they show.
        let overlay = NSImageView(frame: web.frame)
        overlay.image = picture
        overlay.imageScaling = .scaleAxesIndependently
        parent.addSubview(overlay, positioned: .above, relativeTo: web)
        result.overlays.append(overlay)
      }
      try? await Task.sleep(for: .milliseconds(300))
      return result
    }

    /// A hosted runner's `takeSnapshot` leaves every canvas empty (a chart is one), so each canvas is shown as an image of itself
    /// for the picture and put back after it.
    private static func snapshot(_ web: WKWebView, _ configuration: WKSnapshotConfiguration) async -> NSImage? {
      let show = """
        await Promise.all([...document.querySelectorAll("canvas")].filter((canvas) => canvas.width && canvas.height).map((canvas) => {
          const still = document.createElement("img");
          still.dataset.irisStill = "";
          still.src = canvas.toDataURL();
          Object.assign(still.style, {
            position: "absolute", left: canvas.offsetLeft + "px", top: canvas.offsetTop + "px",
            width: canvas.offsetWidth + "px", height: canvas.offsetHeight + "px",
          });
          canvas.after(still);
          canvas.style.visibility = "hidden";
          return still.decode();
        }));
        """
      let restore = """
        for (const still of document.querySelectorAll("img[data-iris-still]")) still.remove();
        for (const canvas of document.querySelectorAll("canvas")) canvas.style.visibility = "";
        """
      do {
        _ = try await web.callAsyncJavaScript(show, contentWorld: .page)
      } catch {
        artifactLogger.error("canvases not shown for the snapshot: \(String(describing: error), privacy: .public)")
      }
      let picture = try? await web.takeSnapshot(configuration: configuration)
      _ = try? await web.callAsyncJavaScript(restore, contentWorld: .page)
      return picture
    }

    /// The part of a web view its window shows, in the web view's coordinates: the window and its scroll views clip it
    /// (`visibleRect`), and a SwiftUI `.clipped()` or `clipShape` is a layer mask on an ancestor whose shapes are the clips (a
    /// preview card shows the top of a page that is laid out whole).
    static func shownRect(of web: WKWebView) -> CGRect {
      var shown = web.bounds.intersection(web.visibleRect)
      var ancestor = web.superview
      while let view = ancestor {
        for shape in view.layer?.mask?.sublayers ?? [] where !shape.frame.isEmpty {
          shown = shown.intersection(web.convert(shape.frame, from: view))
        }
        ancestor = view.superview
      }
      return shown
    }

    private static func isBlank(_ image: NSImage) -> Bool {
      guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return true }
      return NSBitmapImageRep(cgImage: pixels).isSingleColor
    }

    /// The band of a whole-web-view picture that the window shows: `shown` in the view's own coordinates, cut from the picture of
    /// `bounds`. Nil when it cannot be cut, which the callers read as blank.
    private static func band(of picture: NSImage, shown: CGRect, in bounds: CGRect) -> NSImage? {
      guard let pixels = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
      guard bounds.width > 0, bounds.height > 0 else { return nil }
      let scaleX = CGFloat(pixels.width) / bounds.width
      let scaleY = CGFloat(pixels.height) / bounds.height
      let rect = CGRect(
        x: (shown.minX - bounds.minX) * scaleX, y: (shown.minY - bounds.minY) * scaleY,
        width: shown.width * scaleX, height: shown.height * scaleY
      ).integral
      guard let part = pixels.cropping(to: rect) else { return nil }
      return NSImage(cgImage: part, size: shown.size)
    }

    /// Waits (up to 10 s) until the page shows text: a page whose text has not been painted yet is blank in its snapshot.
    private static func awaitText(_ web: WKWebView) async {
      for _ in 0..<33 {
        let script = "document.body ? document.body.innerText.trim().length : 0"
        let length = (try? await web.evaluateJavaScript(script)) as? Int ?? 0
        if length > 0 { return }
        try? await Task.sleep(for: .milliseconds(300))
      }
    }

    private static func isBlankBand(_ picture: NSImage?, shown: CGRect, in bounds: CGRect) -> Bool {
      guard let picture, let part = band(of: picture, shown: shown, in: bounds) else { return true }
      return isBlank(part)
    }

    static func webViews(in view: NSView) -> [WKWebView] {
      (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }
  }
#endif
