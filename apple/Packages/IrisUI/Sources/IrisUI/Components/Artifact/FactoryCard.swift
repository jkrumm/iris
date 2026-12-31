import SwiftUI

#if os(iOS)
  import SafariServices
#endif

extension ArtifactAsset {
  /// A document with no format is the server's card of a factory document (`iris-doc artifact=<id>`): no file is behind it, and
  /// it opens the Console's own page.
  var isFactoryCard: Bool { kind == .doc && format == nil }
}

enum FactoryPage {
  /// The Console page of the document the fence's first line names; `nil` without a Console or without an id.
  static func url(fence source: String, console: URL?) -> URL? {
    guard let console, ["http", "https"].contains(console.scheme?.lowercased() ?? ""),
      let line = source.split(whereSeparator: \.isNewline).first,
      let match = line.firstMatch(of: #/\sartifact="?(artifact_[0-9a-f-]+)/#)
    else { return nil }
    return console.appending(path: "artifacts/\(match.1)")
  }
}

extension EnvironmentValues {
  /// The base address of the factory's Console; `nil` shows the fence of a factory document as code.
  @Entry public var factoryConsole: URL?
}

#if os(iOS)
  /// The system's browser view over the app: the Console takes the tailnet peer as the caller, so there is no session to keep.
  struct FactoryBrowser: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
      var onDone: () -> Void = {}
      func safariViewControllerDidFinish(_ controller: SFSafariViewController) { onDone() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> SFSafariViewController {
      let controller = SFSafariViewController(url: url)
      controller.delegate = context.coordinator
      return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {
      context.coordinator.onDone = { dismiss() }
    }
  }
#endif

/// Opens a factory page: the system browser view on the iPhone, the default browser on the Mac (`openURL`, which the caller
/// calls there).
struct FactoryPagePresentation: ViewModifier {
  @Binding var page: URL?

  func body(content: Content) -> some View {
    #if os(iOS)
      content.fullScreenCover(isPresented: Binding(get: { page != nil }, set: { if !$0 { page = nil } })) {
        if let page { FactoryBrowser(url: page).ignoresSafeArea() }
      }
    #else
      content
    #endif
  }
}
