import IrisCore
import IrisUI
import SwiftUI

/// The searchable list of every artifact; an item opens the viewer, which leads back to its conversation.
struct ArtifactGalleryView: View {
  @Bindable var model: ArtifactGalleryModel
  let makeViewer: (ArtifactItem) async -> ArtifactViewerRequest?
  let artifacts: ArtifactStore

  @Environment(ConversationRouter.self) private var router
  @State private var shown: Shown?
  @State private var opening: String?
  @State private var openFailed = false

  private struct Shown: Identifiable {
    let item: ArtifactItem
    let request: ArtifactViewerRequest
    var id: String { item.id }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.items) { item in
          row(item)
          Divider().overlay(Theme.divider)
        }
        if model.hasMore, model.pageFailed {
          Button(String(localized: "Try again", comment: "Retries the stats load")) { Task { await model.loadMore() } }
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.tapTarget)
        } else if model.hasMore {
          ProgressView()
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.md)
            .task(id: model.items.count) { await model.loadMore() }
        }
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
    }
    .accessibilityIdentifier("artifacts.view")
    .contentMargins(.bottom, Theme.Spacing.gutter, for: .scrollContent)
    .overlay { placeholder }
    .takeBanner()
    .background(Theme.Surface.background)
    .navigationTitle(String(localized: "All artifacts", comment: "Agents tab row"))
    .navigationBarTitleDisplayMode(.inline)
    .searchable(
      text: $model.query, placement: .navigationBarDrawer(displayMode: .always),
      prompt: Text("Search artifacts", comment: "Search field of the artifact list")
    )
    .task(id: model.query) {
      // A pause in the typing before the server is asked; the first load has nothing to wait for.
      if model.isLoaded {
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
      }
      await model.load()
    }
    .refreshable { await model.load() }
    .fullScreenCover(item: $shown) { shown in
      ArtifactViewer(request: shown.request)
        .environment(\.artifactStore, artifacts)
        .safeAreaInset(edge: .bottom) { conversationButton(shown.item) }
    }
    .alert(
      String(localized: "Could not open this artifact", comment: "Alert title"), isPresented: $openFailed
    ) {
      Button(String(localized: "OK", comment: "Dismisses the take failure alert"), role: .cancel) {}
    }
  }

  private func row(_ item: ArtifactItem) -> some View {
    Button {
      open(item)
    } label: {
      HStack(spacing: Theme.Spacing.md) {
        Image(systemName: Self.symbol(item))
          .themeFont(.body)
          .foregroundStyle(Theme.Ink.muted)
          .frame(width: SettingsRowMetrics.iconWidth)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
          Group {
            if let title = item.title {
              Text(verbatim: title)
            } else {
              Text("Untitled", comment: "An artifact without a title and without a headline")
            }
          }
          .themeFont(.subheadline)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          Text(verbatim: item.createdAt.formatted(.relative(presentation: .named)))
            .themeFont(.caption)
            .foregroundStyle(Theme.Ink.muted)
        }
        Spacer(minLength: 0)
        if opening == item.id {
          ProgressView()
        } else if item.favorite {
          Image(systemName: "star.fill")
            .themeFont(.caption)
            .foregroundStyle(Theme.Status.warn)
            .accessibilityLabel(Text("Favorite", comment: "VoiceOver: the star of an artifact's memo"))
        }
      }
      .padding(.vertical, Theme.Spacing.rowVertical)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("artifacts.item")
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

  private func conversationButton(_ item: ArtifactItem) -> some View {
    Button {
      shown = nil
      router.open(ConversationLink(memoID: item.memoId))
    } label: {
      Label(
        String(localized: "Go to conversation", comment: "Artifact viewer: opens the memo the artifact came from"),
        systemImage: "bubble.left.and.text.bubble.right"
      )
      .themeFont(.subheadline, weight: .semibold)
      .frame(maxWidth: .infinity, minHeight: Theme.Spacing.tapTarget)
    }
    .buttonStyle(.glass)
    .padding(.horizontal, Theme.Spacing.screenMargin)
    .accessibilityIdentifier("artifacts.conversation")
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
      shown = Shown(item: item, request: request)
    }
  }

  private static func symbol(_ item: ArtifactItem) -> String {
    switch (item.kind, item.format) {
    case (.show, _): "chart.bar"
    case (.doc, .html): "chevron.left.forwardslash.chevron.right"
    case (.doc, _): "doc.richtext"
    }
  }
}
