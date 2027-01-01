import IrisCore
import IrisUI
import SwiftUI

/// The Agents tab: the open questions (the most urgent as a full card, the others as one line), the pinned cards, the last
/// answered questions and the way to every artifact.
struct AgentsView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let model: AgentsModel
  /// A server is saved: without one there is nothing to load and nothing to mark offline.
  let isConfigured: Bool
  /// Opens the composer (the record buttons' Text).
  let onCompose: () -> Void
  let makeGallery: () -> ArtifactGalleryModel
  let makeViewer: (ArtifactItem) async -> ArtifactViewerRequest?
  let artifacts: ArtifactStore

  @Environment(\.locale) private var locale
  @State private var islands = ArtifactIslandBudget()
  @State private var showsDone = false
  @State private var path: [Screen] = []

  enum Screen: Hashable {
    case artifacts
  }

  var body: some View {
    NavigationStack(path: $path) {
      TimelineView(.everyMinute) { context in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: Theme.Spacing.gutter) {
            if model.isOffline { offlineNotice(at: context.date) }
            needsYou(now: context.date)
            pinned(now: context.date)
            if model.isEmpty { empty }
            done
            allArtifacts
          }
          .padding(.horizontal, Theme.Spacing.screenMargin)
          .padding(.top, Theme.Spacing.sectionTop)
        }
        .accessibilityIdentifier("agents.view")
        .contentMargins(.bottom, Theme.Spacing.gutter, for: .scrollContent)
        .recordBar(fadesContent: true, onCompose: onCompose)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refresh() }
        .task { if isConfigured { await model.load(joins: true) } }
      }
      .takeBanner()
      .background(Theme.Surface.background)
      .toolbarVisibility(.hidden, for: .navigationBar)
      .statusBarScrim()
      .navigationDestination(for: Screen.self) { _ in
        BuiltOnce(make: makeGallery) { gallery in
          ArtifactGalleryView(model: gallery, makeViewer: makeViewer, artifacts: artifacts)
        }
      }
    }
    .environment(\.artifactIslandBudget, islands)
    .onDisappear { model.leave() }
  }

  // MARK: Questions

  @ViewBuilder private func needsYou(now: Date) -> some View {
    let cards = model.needsYou
    if !cards.isEmpty {
      section(String(localized: "Needs you", comment: "Agents tab section: open questions"), count: model.openCount) {
        ForEach(cards, id: \.ask.id) { card in
          if card.ask.state != .open || card.ask.id == model.mostUrgentID || model.isExpanded(card.ask.id) {
            AskCard(model: card)
              // Once shown in full it stays so: a more urgent newcomer must not fold the card being typed into.
              .onAppear { model.expand(card.ask.id) }
          } else {
            AskRow(ask: card.ask, now: now) {
              // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
              withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { model.expand(card.ask.id) }
            }
          }
        }
      }
    }
  }

  @ViewBuilder private var done: some View {
    let cards = model.done
    if !cards.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
        Button {
          // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
          withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { showsDone.toggle() }
        } label: {
          HStack {
            DetailSectionLabel(
              String(localized: "Done", comment: "Agents tab section: answered questions, folded"), isUppercase: false)
            Spacer(minLength: Theme.Spacing.sm)
            Image(systemName: showsDone ? "chevron.up" : "chevron.down")
              .themeFont(.caption, weight: .semibold)
              .foregroundStyle(Theme.Ink.faint)
              .accessibilityHidden(true)
          }
          .padding(.horizontal, Theme.Spacing.xs)
          .frame(minHeight: Theme.Spacing.tapTarget)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agents.done")
        if showsDone {
          ForEach(cards, id: \.ask.id) { card in AskCard(model: card) }
        }
      }
    }
  }

  // MARK: Pins

  @ViewBuilder private func pinned(now: Date) -> some View {
    let pins = model.visiblePins
    if !pins.isEmpty {
      section(String(localized: "Pinned", comment: "Agents tab section: live cards agents keep current")) {
        ForEach(pins) { pin in
          PinCard(
            pin: pin,
            isCollapsed: Binding(get: { model.isCollapsed(pin.key) }, set: { model.setCollapsed(pin.key, $0) }),
            now: now
          )
          .contextMenu {
            PinSender(pin: pin)
            Button(
              String(localized: "Hide on this device", comment: "Long press on a pinned card"),
              systemImage: "eye.slash"
            ) {
              // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
              withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { model.hide(pin.key) }
            }
          }
        }
      }
    }
  }

  // MARK: The rest

  private func section(_ title: String, count: Int? = nil, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      HStack {
        DetailSectionLabel(title, isUppercase: false)
        Spacer(minLength: Theme.Spacing.sm)
        if let count, count > 0 {
          DetailSectionLabel(count.formatted(), isUppercase: false)
            .fixedSize()
            .accessibilityIdentifier("agents.openCount")
        }
      }
      .padding(.horizontal, Theme.Spacing.xs)
      content()
    }
  }

  private var empty: some View {
    Text("Agents can ask you questions and pin live cards here.", comment: "Agents tab with no questions and no pins")
      .themeFont(.callout)
      .foregroundStyle(Theme.Ink.muted)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.vertical, Theme.Spacing.xl)
      .accessibilityIdentifier("agents.empty")
  }

  private var allArtifacts: some View {
    SettingsGroup {
      NavigationLink(value: Screen.artifacts) {
        SettingsLinkRow(
          systemImage: "square.grid.2x2", title: String(localized: "All artifacts", comment: "Agents tab row"),
          detail: String(localized: "Charts, tables and documents from replies", comment: "Agents tab row detail"))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("agents.artifacts")
    }
  }

  /// No connection: the last state, with its age.
  private func offlineNotice(at now: Date) -> some View {
    HStack(spacing: Theme.Spacing.sm) {
      Image(systemName: "wifi.slash")
        .accessibilityHidden(true)
      if let loadedAt = model.loadedAt {
        Text(
          "Offline. As of \(AgentsText.age(loadedAt, now: now, locale: locale))",
          comment: "Agents tab without a connection: how old it is")
      } else {
        Text("Offline. Nothing was loaded yet.", comment: "Agents tab without a connection and no saved state")
      }
    }
    .themeFont(.footnote)
    .foregroundStyle(Theme.Status.warn)
    .padding(.horizontal, Theme.Spacing.xs)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("agents.offline")
  }
}
