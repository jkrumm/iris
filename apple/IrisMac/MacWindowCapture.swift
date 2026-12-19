import AppKit

/// How the app draws one of its own windows into a bitmap: the snapshot run (`MacSnapshotRun`, Debug) and the live shots
/// (`MacShots`) share it.
enum MacWindowCapture {
  /// The window server's picture of one of this app's own windows. `CGWindowListCreateImage` is marked unavailable in the macOS
  /// SDK (ScreenCaptureKit replaces it, and asks for a Screen Recording grant a remote shell cannot give); the symbol is still in
  /// CoreGraphics and answers for an app's own windows without one, so it is looked up at run time.
  static func windowImage(_ window: NSWindow, includingSheet: Bool = false) -> CGImage? {
    typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGWindowListCreateImage") else {
      return nil
    }
    let create = unsafeBitCast(symbol, to: Create.self)
    let includingWindow: UInt32 = 1 << 3
    let boundsIgnoreFraming: UInt32 = 1 << 0
    // A sheet is a window above its parent: the screen's rectangle of the parent, with the windows above it.
    if includingSheet, let screenHeight = NSScreen.screens.first?.frame.height {
      let frame = window.frame
      let rect = CGRect(x: frame.minX, y: screenHeight - frame.maxY, width: frame.width, height: frame.height)
      let aboveWindow: UInt32 = 1 << 1
      return create(rect, includingWindow | aboveWindow, UInt32(window.windowNumber), 0)?.takeRetainedValue()
    }
    return create(.null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming)?.takeRetainedValue()
  }

  /// The content view drawn by the app itself: no title bar, and no web content (it is drawn out of process).
  static func contentBitmap(of window: NSWindow) -> NSBitmapImageRep? {
    guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
      return nil
    }
    view.layoutSubtreeIfNeeded()
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
  }
}

extension NSBitmapImageRep {
  /// Every pixel equals the first one: a picture of nothing.
  var isSingleColor: Bool {
    guard let data = bitmapData else { return false }
    let bytesPerPixel = max(bitsPerPixel / 8, 1)
    for row in 0..<pixelsHigh {
      let line = data + row * bytesPerRow
      for pixel in 0..<pixelsWide {
        for byte in 0..<bytesPerPixel where line[pixel * bytesPerPixel + byte] != data[byte] { return false }
      }
    }
    return true
  }
}
