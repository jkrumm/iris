import SwiftUI

/// The part of a conversation on screen: the turns to draw, and "Earlier messages" while there are older ones.
public struct ConversationWindow {
  public let turns: [ConversationTurn]
  public let showEarlier: (() -> Void)?
}

/// The button above the oldest shown turn.
public struct EarlierMessagesButton: View {
  private let action: () -> Void

  public init(action: @escaping () -> Void) {
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      Text("Earlier messages", bundle: #bundle, comment: "Button above a long conversation: shows older messages")
        .themeFont(.footnote, weight: .semibold)
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
    .tint(Theme.Accent.tint)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("thread.earlier")
  }
}

/// Where the turn list reports the height of its newest turn. A reference, so the environment holds one value for the scroll
/// view's whole life.
@MainActor
final class NewestTurnHeight {
  private(set) var id: String?
  private(set) var height: CGFloat = 0
  var onChange: (@MainActor () -> Void)?

  func report(_ id: String, _ height: CGFloat) {
    self.id = id
    self.height = height
    onChange?()
  }
}

extension EnvironmentValues {
  @Entry var newestTurnHeight: NewestTurnHeight?
}

/// What the scroll view reports while it moves: kept out of the view's own state, so a scroll redraws no turn.
@MainActor
private final class Place {
  /// The opening position is kept while the content is still laying out, until the reader scrolls.
  var isSettling = true
  var follows = true
  var isInteracting = false
  /// The offset and content height when "Earlier messages" was tapped: what keeps the place on screen.
  var held: (offset: CGFloat, height: CGFloat)?
  var metrics = ScrollMetrics()
  let newest = NewestTurnHeight()
}

private struct ScrollMetrics: Equatable, Sendable {
  var offset: CGFloat = 0
  var height: CGFloat = 0
  var viewport: CGFloat = 0

  var isAtBottom: Bool { offset + viewport >= height - 24 }
}

/// The scroll view of a conversation, on both platforms. It shows the newest turns, opens where ``ConversationOpening`` says
/// (with the unread count as it was when the conversation loaded, before the read mark moves), and follows new and streaming
/// text only while the reader is at the bottom. A question that joins the conversation brings the bottom back.
public struct ConversationScroll<Content: View>: View {
  private let turns: [ConversationTurn]
  private let unread: Int
  private let isLoaded: Bool
  private let isConversation: Bool
  private let onInteraction: () -> Void
  private let content: (ConversationWindow) -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var position = ScrollPosition()
  /// The oldest turns behind "Earlier messages"; `nil` until the conversation has loaded.
  @State private var hidden: Int?
  @State private var openingUnread = 0
  @State private var place = Place()

  /// - Parameters:
  ///   - unread: The posts after the read mark.
  ///   - isLoaded: The conversation is all here, with its unread count.
  ///   - isConversation: `false` for a document, which opens at its top and stays there.
  ///   - onInteraction: The reader's finger or pointer is scrolling.
  public init(
    turns: [ConversationTurn], unread: Int, isLoaded: Bool, isConversation: Bool = true,
    onInteraction: @escaping () -> Void = {}, @ViewBuilder content: @escaping (ConversationWindow) -> Content
  ) {
    self.turns = turns
    self.unread = unread
    self.isLoaded = isLoaded
    self.isConversation = isConversation
    self.onInteraction = onInteraction
    self.content = content
  }

  private static var bottom: String { "conversation.bottom" }

  private var hiddenCount: Int {
    min(hidden ?? max(0, turns.count - ConversationOpening.pageSize), turns.count)
  }

  public var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          content(window)
          Color.clear.frame(height: 1).id(Self.bottom)
        }
        .environment(\.newestTurnHeight, place.newest)
      }
      .onAppear {
        place.newest.onChange = { if place.isSettling { open(proxy) } }
      }
      .scrollPosition($position)
      .defaultScrollAnchor(isConversation ? .bottom : .top, for: .initialOffset)
      .onScrollPhaseChange { _, phase in
        place.isInteracting = phase == .tracking || phase == .interacting || phase == .decelerating
        guard phase == .interacting else { return }
        place.isSettling = false
        place.held = nil
        onInteraction()
      }
      .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
        ScrollMetrics(
          offset: geometry.contentOffset.y + geometry.contentInsets.top, height: geometry.contentSize.height,
          viewport: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom)
      } action: { old, new in
        place.metrics = new
        let onlyScrolled = old.height == new.height && old.viewport == new.viewport
        if onlyScrolled || place.isInteracting {
          place.follows = new.isAtBottom
        } else if let held = place.held, new.height != held.height {
          // Once: what grows afterwards (a streaming answer) is not what the tap added above.
          place.held = nil
          position.scrollTo(y: held.offset + new.height - held.height)
        } else if place.isSettling && hidden != nil {
          open(proxy)
        } else if place.follows && isConversation {
          proxy.scrollTo(Self.bottom, anchor: .bottom)
        }
      }
      .onChange(of: isLoaded && isConversation, initial: true) { load(proxy) }
      // A question that joins the conversation (a reply sent from here) is shown, wherever the reader was.
      .onChange(of: newestQuestion) {
        guard isConversation, !place.isSettling else { return }
        place.follows = true
        place.held = nil
        // swiftlint:disable:next raw_animation - already resolved against Reduce Motion, basalt-swift has no `withBasaltAnimation`
        withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
      }
      // Rendering that lands late (diagrams, pictures) moves the opening position until here.
      .task(id: hidden != nil) {
        guard hidden != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
        place.isSettling = false
      }
    }
  }

  private var newestQuestion: String? {
    turns.last(where: \.isQuestion).map { $0.memoID ?? $0.id }
  }

  private var window: ConversationWindow {
    let count = hiddenCount
    return ConversationWindow(
      turns: Array(turns.dropFirst(count)),
      showEarlier: count == 0
        ? nil
        : {
          place.isSettling = false
          place.follows = false
          place.held = (place.metrics.offset, place.metrics.height)
          hidden = max(0, count - ConversationOpening.pageSize)
        })
  }

  private func load(_ proxy: ScrollViewProxy) {
    guard isConversation, isLoaded, hidden == nil else { return }
    openingUnread = unread
    hidden = ConversationOpening.hiddenCount(turns: turns, unread: unread)
    // After the layout of the loaded turns.
    Task { if place.isSettling { open(proxy) } }
  }

  private func open(_ proxy: ScrollViewProxy) {
    guard isConversation, hidden != nil else { return }
    let answerHeight = place.newest.id == turns.last?.id ? place.newest.height : nil
    let opening = ConversationOpening.choose(
      turns: turns, unread: openingUnread, newestAnswerHeight: answerHeight,
      viewportHeight: place.metrics.viewport)
    switch opening {
    case .bottom:
      place.follows = true
      proxy.scrollTo(Self.bottom, anchor: .bottom)
    case .turn(let id):
      place.follows = false
      proxy.scrollTo(id, anchor: .top)
    }
  }
}
