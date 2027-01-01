import CoreGraphics
import Foundation

@testable import IrisUI

/// A page with no web view. A card snapshot never shows web content, and a real page in the hierarchy makes the snapshot wait
/// for its WebContent process, which on a loaded runner takes longer than the assertion does.
@MainActor
private final class ViewlessPage: ArtifactPage {
  var onHeight: ((CGFloat) -> Void)?
  func begin(borrower: String) {}
  func end() {}
  func render(_ content: ArtifactPageContent) async -> ArtifactRendering? {
    try? await Task.sleep(for: .seconds(3600))
    return nil
  }
  func snapshot() async -> CGImage? { nil }
  func teardown() {}
}

extension ArtifactPagePool {
  /// Cards keep their empty space at its height.
  static let viewless = ArtifactPagePool(maxLive: 3) { _ in ViewlessPage() }
}
