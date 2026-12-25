import SwiftUI

/// Which addresses a tapped link may open. A reply is written by a model from strangers' text and a link hides its target behind
/// its label, so a file, a network share or another app's scheme never reaches the system.
enum LinkPolicy {
  /// What a link may leave for, in a reply and in an artifact.
  static let webSchemes: Set<String> = ["http", "https", "mailto", "tel"]

  /// A reply may also open a conversation of this app (`iris:`); an artifact may not.
  private static let replySchemes = webSchemes.union(["iris"])

  static func opensFromReply(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return replySchemes.contains(scheme)
  }
}

extension View {
  /// Every link below this view opens only what `LinkPolicy` lets a reply open; any other is dropped without a word. Set once on
  /// each root that renders replies.
  public func replyLinks() -> some View {
    environment(
      \.openURL, OpenURLAction { url in LinkPolicy.opensFromReply(url) ? .systemAction : .discarded })
  }
}
