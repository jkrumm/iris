import IrisCore
import IrisUI
import SwiftUI

/// The Agents view of the main window (plan exhibit E of Issue 7783): the open questions in a column of at most
/// `Theme.Spacing.macAgentsColumn`, the pins beside them while the window is wide enough and below otherwise, the last answered
/// questions folded, and the way to every artifact. Number keys 1 to 5 choose an option of the focused question.
struct MacAgentsView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let root: MacCompositionRoot

  @Environment(\.locale) private var locale
  @State private var islands: ArtifactIslandBudget
  @State private var focusedID: String?
  @State private var showsDone = false
  @State private var isWide = false
  @State private var path: [Screen] = []
  @FocusState private var keysFocused: Bool

  enum Screen: Hashable {
    case artifacts
  }

  /// `islands` is the pins' live-island budget; the snapshot run passes its own to mark the pins on screen (a host with no display never reports it).
  init(root: MacCompositionRoot, islands: ArtifactIslandBudget = ArtifactIslandBudget()) {
    self.root = root
    _islands = State(initialValue: islands)
  }

  private var model: AgentsModel { root.agents }

  /// The room both columns need: the questions at their width, the pins at their least, the gutter and the two margins.
  private nonisolated static let wideThreshold =
    Theme.Spacing.macAgentsColumn + Theme.Spacing.macPinsMin + Theme.Spacing.gutter + 2 * Theme.Spacing.macDetailMargin

  var body: some View {
    NavigationStack(path: $path) {
      TimelineView(.everyMinute) { context in
        ScrollView {
          VStack(alignment: .leading, spacing: Theme.Spacing.gutter) {
            if model.isOffline { offlineNotice(at: context.date) }
            columns(now: context.date)
            if model.isEmpty { empty }
            done
            allArtifacts
          }
          .padding(Theme.Spacing.macDetailMargin)
          .frame(maxWidth: .infinity, alignment: .leading)
          .focusable()
          .focused($keysFocused)
          .focusEffectDisabled()
          .onKeyPress(characters: .decimalDigits, phases: .down) { press in handle(press) }
        }
        .onGeometryChange(for: Bool.self) {
          $0.size.width >= Self.wideThreshold
        } action: {
          isWide = $0
        }
      }
      .background(Theme.Surface.background)
      .navigationDestination(for: Screen.self) { _ in
        BuiltOnce(make: root.makeGallery) { gallery in
          MacArtifactGallery(model: gallery, makeViewer: root.viewerRequest(for:))
        }
      }
    }
    .environment(\.artifactIslandBudget, islands)
    .environment(\.openArtifact, OpenArtifactAction { openWindow(id: MacWindowID.artifact, value: $0) })
    .task(id: root.agentsFocusRequest) {
      // A click on a banner names the ask to look at.
      guard let id = root.takeAgentsFocus() else { return }
      focus(id)
    }
    .task { keysFocused = true }
    // Pin events load nothing while this view is away. A task of its own: leaving must not cancel a load into "offline".
    .onAppear { Task { await root.loadAgents(joins: true) } }
    .onDisappear { model.leave() }
    .accessibilityIdentifier("mac.agents")
  }

  @Environment(\.openWindow) private var openWindow

  // MARK: Focus and keys

  /// The ask the number keys act on: the one last clicked or opened while it is still open, else the most urgent.
  private var activeID: String? {
    if let focusedID, model.needsYou.contains(where: { $0.ask.id == focusedID && $0.ask.state == .open }) {
      return focusedID
    }
    return model.mostUrgentID
  }

  private var activeCard: AskCardModel? { model.needsYou.first { $0.ask.id == activeID } }

  private func focus(_ id: String) {
    focusedID = id
    model.expand(id)
    keysFocused = true
  }

  private func handle(_ press: KeyPress) -> KeyPress.Result {
    guard press.modifiers.isEmpty, let key = press.characters.first, let card = activeCard,
      MacAskKeys.isBound(key, on: card)
    else { return .ignored }
    Task { await MacAskKeys.press(key, on: card) }
    return .handled
  }

  // MARK: Columns

  /// One layout that turns from rows into columns, never two branches: a branch switch builds the pins again (a new web page each),
  /// and the pane starts narrow and widens once its width is measured, so every pin was built twice.
  private func columns(now: Date) -> some View {
    let layout =
      isWide
      ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Spacing.gutter))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.gutter))
    return layout {
      needsYou(now: now)
        .frame(maxWidth: Theme.Spacing.macAgentsColumn, alignment: .topLeading)
        .layoutPriority(1)
      pinned(now: now)
        .frame(
          minWidth: isWide ? Theme.Spacing.macPinsMin : nil,
          maxWidth: isWide ? Theme.Spacing.macPinsMax : Theme.Spacing.macAgentsColumn, alignment: .topLeading)
    }
  }

  // MARK: Questions

  @ViewBuilder private func needsYou(now: Date) -> some View {
    let cards = model.needsYou
    if !cards.isEmpty {
      section(String(localized: "Needs you", comment: "Agents tab section: open questions"), count: model.openCount) {
        ForEach(cards, id: \.ask.id) { card in
          if card.ask.state != .open || card.ask.id == model.mostUrgentID || model.isExpanded(card.ask.id) {
            // swiftlint:disable:next accessibility_trait_for_button - the row is no button: the list selects it, the tap only repeats a choice
            AskCard(model: card, showsKeys: card.ask.id == activeID)
              .overlay { focusRing(card) }
              // Once shown in full it stays so: a more urgent newcomer must not fold the card being typed into.
              .onAppear { model.expand(card.ask.id) }
              .simultaneousGesture(TapGesture().onEnded { focusedID = card.ask.id })
          } else {
            AskRow(ask: card.ask, now: now) {
              // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
              withAnimation(Theme.Motion.resolved(.snappy, reduceMotion: reduceMotion)) { focus(card.ask.id) }
            }
          }
        }
      }
    }
  }

  /// With several questions open in full, the one the keys act on has an outline.
  @ViewBuilder private func focusRing(_ card: AskCardModel) -> some View {
    if card.ask.id == activeID, model.needsYou.filter({ $0.ask.state == .open }).count > 1 {
      RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.Accent.fill, lineWidth: 1.5)
        .allowsHitTesting(false)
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
            Image(systemName: showsDone ? "chevron.up" : "chevron.down")
              .macFont(.caption, weight: .semibold)
              .foregroundStyle(Theme.Ink.faint)
              .accessibilityHidden(true)
            Spacer(minLength: Theme.Spacing.sm)
          }
          .padding(.horizontal, Theme.Spacing.xs)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mac.agents.done")
        if showsDone {
          ForEach(cards, id: \.ask.id) { card in AskCard(model: card) }
        }
      }
      .frame(maxWidth: Theme.Spacing.macAgentsColumn, alignment: .leading)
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
          .contextMenu { PinSender(pin: pin) }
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
            .accessibilityIdentifier("mac.agents.openCount")
        }
      }
      .padding(.horizontal, Theme.Spacing.xs)
      content()
    }
  }

  private var empty: some View {
    Text("Agents can ask you questions and pin live cards here.", comment: "Agents tab with no questions and no pins")
      .macFont(.body)
      .foregroundStyle(Theme.Ink.muted)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.vertical, Theme.Spacing.xl)
      .accessibilityIdentifier("mac.agents.empty")
  }

  private var allArtifacts: some View {
    Button {
      path.append(.artifacts)
    } label: {
      HStack(spacing: Theme.Spacing.md) {
        Image(systemName: "square.grid.2x2")
          .macFont(.body)
          .foregroundStyle(Theme.Ink.muted)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Theme.Spacing.macRowLineGap) {
          Text("All artifacts", comment: "Agents tab row").macFont(.body).foregroundStyle(Theme.Ink.primary)
          Text("Charts, tables and documents from replies", comment: "Agents tab row detail")
            .macFont(.caption)
            .foregroundStyle(Theme.Ink.muted)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right")
          .macFont(.caption, weight: .semibold)
          .foregroundStyle(Theme.Ink.faint)
          .accessibilityHidden(true)
      }
      .detailCard()
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .frame(maxWidth: Theme.Spacing.macAgentsColumn, alignment: .leading)
    .accessibilityIdentifier("mac.agents.artifacts")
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
    .macFont(.caption)
    .foregroundStyle(Theme.Status.warn)
    .padding(.horizontal, Theme.Spacing.xs)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("mac.agents.offline")
  }
}
