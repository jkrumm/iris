import BasaltUI
import SwiftUI

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

/// One artifact on its own: full screen on iOS, a window on the Mac. The same page as inline, scrollable, with Share (the raw
/// spec or document as a file) and Copy (its text). A file that fails to load or that the renderer refuses is its fence as code
/// with a retry.
public struct ArtifactViewer: View {
  private let request: ArtifactViewerRequest
  @Environment(\.artifactStore) private var store
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dismiss) private var dismiss
  @State private var isRefused = false
  @State private var shareFile: URL?
  @State private var copied = false
  @State private var zoomed: ZoomedImage?
  @AppStorage("artifactTextSize") private var textSizeRaw = ArtifactTextSize.standard.rawValue

  public init(request: ArtifactViewerRequest) {
    self.request = request
  }

  private var asset: ArtifactAsset { request.asset }
  private var textSize: ArtifactTextSize { ArtifactTextSize(rawValue: textSizeRaw) ?? .standard }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
      header
        .padding(.horizontal, Theme.Spacing.md)
      content
        .padding(.horizontal, Theme.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .padding(.vertical, Theme.Spacing.md)
    #if os(macOS)
      .frame(minWidth: 640, minHeight: 480)
    #endif
    .background(Theme.Surface.background)
    .modifier(ArtifactZoomPresentation(zoomed: $zoomed))
    .task(id: asset.ref) { await store?.load(asset.ref) }
    .task(id: loadedData) {
      guard let loadedData else { return }
      shareFile = try? ArtifactExport.file(for: asset, data: loadedData)
    }
    // A container of its own, so the identifier does not replace the identifiers of the buttons in it.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("artifact.viewer")
  }

  private var phase: ArtifactStore.Phase { store?.phase(for: asset.ref) ?? .failed }

  private var loadedData: Data? {
    if case .loaded(let data) = phase { data } else { nil }
  }

  private var header: some View {
    HStack(spacing: Theme.Spacing.cozy) {
      VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
        Group {
          if let title = ArtifactDocumentTitle.title(for: asset, data: loadedData) {
            Text(verbatim: title)
          } else if asset.kind == .show {
            Text(verbatim: ArtifactLabels.title(for: asset))
          } else {
            Text("Document", bundle: #bundle, comment: "Title of an untitled document artifact in a reply")
          }
        }
        .themeFont(.subheadline)
        .foregroundStyle(Theme.Ink.primary)
        .lineLimit(2)
        Text(verbatim: ArtifactLabels.detail(for: asset))
          .themeFont(.caption)
          .foregroundStyle(Theme.Ink.muted)
      }
      Spacer(minLength: 0)
      if asset.kind == .doc { textSizeMenu }
      Button(action: copy) {
        Label {
          if copied {
            Text("Copied", bundle: #bundle, comment: "The artifact viewer's Copy button after a copy")
          } else {
            Text("Copy", bundle: #bundle, comment: "Copies an artifact's text in the artifact viewer")
          }
        } icon: {
          Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
      }
      .disabled(loadedData == nil)
      .viewerTooltip(
        String(localized: "Copy", bundle: #bundle, comment: "Copies an artifact's text in the artifact viewer"),
        String(
          localized: "Copy the artifact's text", bundle: #bundle,
          comment: "Tooltip sentence of the artifact viewer's Copy"),
        disabledBecause: loadedData == nil
          ? String(
            localized: "The artifact has not loaded yet", bundle: #bundle,
            comment: "Tooltip of the artifact viewer's disabled Copy")
          : nil
      )
      .accessibilityIdentifier("artifact.viewer.copy")
      if let shareFile {
        ShareLink(item: shareFile) {
          Label {
            Text("Share", bundle: #bundle, comment: "Shares an artifact's file from the artifact viewer")
          } icon: {
            Image(systemName: "square.and.arrow.up")
          }
        }
        .viewerTooltip(
          String(localized: "Share", bundle: #bundle, comment: "Shares an artifact's file from the artifact viewer"),
          String(
            localized: "Share the artifact as a file", bundle: #bundle,
            comment: "Tooltip sentence of the artifact viewer's Share")
        )
        .accessibilityIdentifier("artifact.viewer.share")
      }
      #if os(iOS)
        Button {
          dismiss()
        } label: {
          Text("Close", bundle: #bundle, comment: "Closes the full-screen artifact")
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier("artifact.viewer.close")
      #endif
    }
    .labelStyle(.iconOnly)
    .themeFont(.body)
  }

  private var textSizeMenu: some View {
    Menu {
      Picker(selection: $textSizeRaw) {
        ForEach(ArtifactTextSize.allCases, id: \.rawValue) { size in
          size.label.tag(size.rawValue)
        }
      } label: {
        Text("Text size", bundle: #bundle, comment: "Menu in the artifact viewer: the size of a document's text")
      }
    } label: {
      Image(systemName: "textformat.size")
    }
    .viewerTooltip(
      String(
        localized: "Text size", bundle: #bundle, comment: "Menu in the artifact viewer: the size of a document's text"),
      String(
        localized: "Make the document text larger or smaller", bundle: #bundle,
        comment: "Tooltip sentence of the artifact viewer's Text size menu")
    )
    .accessibilityLabel(
      Text("Text size", bundle: #bundle, comment: "Menu in the artifact viewer: the size of a document's text")
    )
    .accessibilityIdentifier("artifact.viewer.textsize")
  }

  @ViewBuilder private var content: some View {
    switch phase {
    case .loading:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    case .failed:
      ScrollView { ArtifactFallbackView(source: request.source, textRole: .callout, retry: retry) }
    case .loaded(let data):
      if !isRefused, let artifact = ArtifactContent(asset: asset, data: data, scheme: colorScheme) {
        ArtifactViewerPage(
          artifact: artifact, isTitled: asset.ownTitle != nil, textScale: textSize.scale,
          onImage: { zoomed = ZoomedImage(image: $0) },
          onRefused: { isRefused = true })
      } else {
        ScrollView { ArtifactFallbackView(source: request.source, textRole: .callout, retry: retry) }
      }
    }
  }

  private func retry() {
    isRefused = false
    Task { await store?.retry(asset.ref) }
  }

  private func copy() {
    guard let loadedData, let text = String(data: loadedData, encoding: .utf8) else { return }
    #if os(iOS)
      UIPasteboard.general.string = text
    #else
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #endif
    copied = true
    Task {
      try? await Task.sleep(for: .seconds(2))
      copied = false
    }
  }
}

extension View {
  /// The tooltip of one of the viewer's icon buttons: the shared one on the Mac, the system help elsewhere.
  @ViewBuilder fileprivate func viewerTooltip(
    _ title: String, _ sentence: String, disabledBecause: String? = nil
  ) -> some View {
    #if os(macOS)
      macTooltip(MacTooltip(title, sentence, disabledBecause: disabledBecause))
    #else
      help(Text(verbatim: title))
    #endif
  }
}

/// The viewer's page: the whole document, scrolling inside the web view, with no frame (the screen is the page). A page of its
/// own, outside the pool, released when the viewer closes.
private struct ArtifactViewerPage: View {
  let artifact: ArtifactContent
  let isTitled: Bool
  let textScale: Double
  let onImage: (CGImage) -> Void
  let onRefused: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  /// Created on appearance: SwiftUI builds a view value on every parent update and a web page is not cheap.
  @State private var page: ArtifactWebPage?

  private var content: ArtifactPageContent {
    ArtifactPageContent(
      entry: artifact.entry, payloadJSON: artifact.payloadJSON, colorScheme: colorScheme, contrast: contrast,
      textScale: textScale, scrollable: true, isTitled: isTitled)
  }

  var body: some View {
    Group {
      if let page {
        WebIslandView(page.island)
      } else {
        Color.clear
      }
    }
    .onAppear {
      guard page == nil else { return }
      let created = ArtifactWebPage(content: content)
      let show = onImage
      created.onImageTap = { source in
        if let image = ArtifactImageData.decode(source) { show(image) }
      }
      created.begin(borrower: "viewer")
      page = created
      render(content, on: created)
    }
    .onChange(of: content) { _, content in
      if let page { render(content, on: page) }
    }
    .onDisappear {
      page?.teardown()
      page = nil
    }
  }

  private func render(_ content: ArtifactPageContent, on page: ArtifactWebPage) {
    let refused = onRefused
    Task {
      let rendering = await page.render(content)
      if self.page === page, rendering?.isRefused != false { refused() }
    }
  }
}

/// A picture of the document tapped in the viewer.
struct ZoomedImage: Identifiable {
  let id = UUID()
  let image: CGImage
}

/// The size of a document's text in the viewer, kept across launches.
enum ArtifactTextSize: String, CaseIterable {
  case small
  case standard
  case large

  /// The factor on the document's 17 px text (`--iris-doc-scale`).
  var scale: Double {
    switch self {
    case .small: 0.9
    case .standard: 1
    case .large: 1.2
    }
  }

  @MainActor @ViewBuilder var label: some View {
    switch self {
    case .small: Text("Small", bundle: #bundle, comment: "Text size choice in the artifact viewer menu")
    case .standard:
      Text("Default", bundle: #bundle, comment: "Text size choice in the artifact viewer menu: the usual size")
    case .large: Text("Large", bundle: #bundle, comment: "Text size choice in the artifact viewer menu")
    }
  }
}

/// A picture of the document, full screen on iOS and a sheet on the Mac.
private struct ArtifactZoomPresentation: ViewModifier {
  @Binding var zoomed: ZoomedImage?

  func body(content: Content) -> some View {
    #if os(iOS)
      content.fullScreenCover(item: $zoomed) { item in
        ZoomableImageView(
          image: item.image,
          title: String(
            localized: "Image", bundle: #bundle, comment: "Title of a picture from a document opened full screen"),
          onClose: { zoomed = nil })
      }
    #else
      content.sheet(item: $zoomed) { item in
        ZoomableImageView(
          image: item.image,
          title: String(
            localized: "Image", bundle: #bundle, comment: "Title of a picture from a document opened full screen"),
          onClose: { zoomed = nil }
        )
        .frame(width: Theme.Spacing.macSheetWidth, height: Theme.Spacing.macSheetHeight)
      }
    #endif
  }
}
