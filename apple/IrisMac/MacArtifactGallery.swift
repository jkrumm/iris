import IrisCore
import IrisUI
import SwiftUI

/// Every reply artifact, newest first and searchable (the iPhone's gallery on the same `ArtifactGalleryModel`); an item opens in
/// the artifact window.
struct MacArtifactGallery: View {
  @Bindable var model: ArtifactGalleryModel
  let makeViewer: (ArtifactItem) async -> ArtifactViewerRequest?

  /// As many columns as fit, newest first: the cards of the conversation, side by side.
  private static let columns = [
    GridItem(.adaptive(minimum: ArtifactPreviewMetrics.rowCardWidth), spacing: Theme.Spacing.cozy, alignment: .top)
  ]

  @Environment(\.openWindow) private var openWindow
  @State private var opening: String?
  @State private var openFailed = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: Theme.Spacing.inset) {
          ForEach(model.items) { item in cell(item) }
        }
        if model.hasMore, model.pageFailed {
          Button(String(localized: "Try again", comment: "Retries the stats load")) { Task { await model.loadMore() } }
            .frame(maxWidth: .infinity)
        } else if model.hasMore {
          ProgressView()
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.md)
            .task(id: model.items.count) { await model.loadMore() }
        }
      }
      .padding(Theme.Spacing.macDetailMargin)
      .frame(maxWidth: .infinity)
    }
    .background(Theme.Surface.background)
    .overlay { placeholder }
    .navigationTitle(String(localized: "All artifacts", comment: "Agents tab row"))
    .searchable(text: $model.query, prompt: Text("Search artifacts", comment: "Search field of the artifact list"))
    .task(id: model.query) {
      // A pause in the typing before the server is asked; the first load has nothing to wait for.
      if model.isLoaded {
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
      }
      await model.load()
    }
    .alert(String(localized: "Could not open this artifact", comment: "Alert title"), isPresented: $openFailed) {
      Button(String(localized: "OK", comment: "Dismisses the take failure alert"), role: .cancel) {}
    }
    .accessibilityIdentifier("mac.artifacts")
  }

  /// The artifact's preview card with its conversation's title and age under it; a click reads the memo and opens the window.
  private func cell(_ item: ArtifactItem) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      ArtifactPreviewCard(
        asset: item.previewAsset, textRole: .footnote, fill: Theme.Surface.panel, identifier: "mac.artifacts.item",
        onOpen: { open(item) }
      )
      .overlay { if opening == item.id { ProgressView().controlSize(.small) } }
      VStack(alignment: .leading, spacing: Theme.Spacing.macRowLineGap) {
        if let conversation = item.threadTitle {
          Text(verbatim: conversation)
            .irisMacFont(.caption)
            .foregroundStyle(Theme.Ink.primary)
            .lineLimit(2)
        }
        Text(verbatim: item.createdAt.formatted(.relative(presentation: .named)))
          .irisMacFont(.caption)
          .foregroundStyle(Theme.Ink.muted)
      }
      .padding(.horizontal, Theme.Spacing.hair)
    }
  }

  @ViewBuilder private var placeholder: some View {
    if model.loadFailed {
      ContentUnavailableView {
        Label(
          String(localized: "Could not load artifacts", comment: "Artifact list error"),
          systemImage: "exclamationmark.triangle")
      } actions: {
        Button(String(localized: "Try again", comment: "Retries the stats load")) { Task { await model.load() } }
      }
    } else if model.isLoaded && model.items.isEmpty {
      if model.query.isEmpty {
        ContentUnavailableView(
          String(localized: "No artifacts yet", comment: "Artifact list empty"), systemImage: "square.grid.2x2")
      } else {
        ContentUnavailableView.search(text: model.query)
      }
    }
  }

  private func open(_ item: ArtifactItem) {
    guard opening == nil else { return }
    opening = item.id
    Task {
      defer { opening = nil }
      guard let request = await makeViewer(item) else {
        openFailed = true
        return
      }
      openWindow(id: MacWindowID.artifact, value: request)
    }
  }
}
