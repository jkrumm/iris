import IrisCore
import IrisUI
import SwiftUI

/// Every reply artifact, newest first and searchable (the iPhone's gallery on the same `ArtifactGalleryModel`); an item opens in
/// the artifact window.
struct MacArtifactGallery: View {
  @Bindable var model: ArtifactGalleryModel
  let makeViewer: (ArtifactItem) async -> ArtifactViewerRequest?

  @Environment(\.openWindow) private var openWindow
  @State private var opening: String?
  @State private var openFailed = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.items) { item in
          row(item)
          MacShellDivider()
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
      .frame(maxWidth: Theme.Spacing.macAgentsColumn, alignment: .leading)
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

  private func row(_ item: ArtifactItem) -> some View {
    Button {
      open(item)
    } label: {
      HStack(spacing: Theme.Spacing.md) {
        Image(systemName: item.symbolName)
          .macFont(.body)
          .foregroundStyle(Theme.Ink.muted)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.macRowLineGap) {
          Group {
            if let title = item.title {
              Text(verbatim: title)
            } else {
              Text("Untitled", comment: "An artifact without a title and without a headline")
            }
          }
          .macFont(.body)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          Text(verbatim: item.createdAt.formatted(.relative(presentation: .named)))
            .macFont(.caption)
            .foregroundStyle(Theme.Ink.muted)
        }
        Spacer(minLength: 0)
        if opening == item.id { ProgressView().controlSize(.small) }
      }
      .padding(.vertical, Theme.Spacing.macRowVertical)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("mac.artifacts.item")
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
