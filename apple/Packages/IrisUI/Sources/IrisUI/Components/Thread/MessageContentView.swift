import CoreGraphics
import IrisCore
import SwiftUI
import Textual

/// An assistant reply laid out block by block: Textual for text, lists, links, code and quotes, the sideways-scrolling table,
/// the server's Mermaid images and the reply's artifacts (``ArtifactBlockView``). A Mermaid or artifact fence the server stored
/// nothing for (no entry in `mermaid` / `artifacts`) shows as code.
///
/// `markdown` may grow (`isStreaming`): the text is published through a ``StreamBuffer`` (80 ms, or a new line after 16 ms),
/// only the last chunk is parsed again and its unfinished markup is stabilized. When `isStreaming` is false the view shows
/// `markdown` as it is, at once.
public struct MessageContentView: View {
  private let markdown: String
  private let isStreaming: Bool
  private let isBuffered: Bool
  private let prepared: [IdentifiedBlock]?
  private let mermaid: [Int: MermaidAsset]
  private let artifacts: [ArtifactAsset.Key: ArtifactAsset]
  private let onOpenImage: (CGImage) -> Void
  private let textRole: Theme.TextRole
  private let ask: ReplyAskSlot?
  private let onOwnAnswer: (() -> Void)?
  @State private var session = StreamSession()
  @Environment(\.factoryConsole) private var factoryConsole

  /// `textRole` is the body size of the text blocks (headings, code and lists scale from it): the iPhone's 16 pt `.callout`, the
  /// Mac passes `.footnote` (13 pt).
  ///
  /// `ask` is what stands for the reply's `iris-ask` fence: its card after the last block, a spinner while the ask is read, and
  /// with `nil` the fence as code. `onOwnAnswer` is the card's "Own answer" (the conversation's reply bar).
  public init(
    markdown: String, isStreaming: Bool = false, mermaid: [Int: MermaidAsset] = [:],
    artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:], textRole: Theme.TextRole = .callout,
    ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil,
    onOpenImage: @escaping (CGImage) -> Void = { _ in }
  ) {
    self.init(
      markdown: markdown, isStreaming: isStreaming, isBuffered: true, prepared: nil, mermaid: mermaid,
      artifacts: artifacts, textRole: textRole, ask: ask, onOwnAnswer: onOwnAnswer, onOpenImage: onOpenImage)
  }

  /// `isBuffered: false` renders every update at once (the caller paces them); `prepared` renders the given blocks as they
  /// are, bypassing the split (the layout of a reply before chunking, for comparison).
  init(
    markdown: String, isStreaming: Bool, isBuffered: Bool, prepared: [IdentifiedBlock]?,
    mermaid: [Int: MermaidAsset] = [:], artifacts: [ArtifactAsset.Key: ArtifactAsset] = [:],
    textRole: Theme.TextRole = .callout, ask: ReplyAskSlot? = nil, onOwnAnswer: (() -> Void)? = nil,
    onOpenImage: @escaping (CGImage) -> Void = { _ in }
  ) {
    self.ask = ask
    self.onOwnAnswer = onOwnAnswer
    self.markdown = markdown
    self.isStreaming = isStreaming
    self.isBuffered = isBuffered
    self.prepared = prepared
    self.mermaid = mermaid
    self.artifacts = artifacts
    self.textRole = textRole
    self.onOpenImage = onOpenImage
  }

  public var body: some View {
    let all = currentBlocks
    let blocks = all.filter { !isReplacedByCard($0.block) }
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Self.layout(blocks, artifacts: artifacts, console: factoryConsole)) { item in
        view(for: item.blocks)
          .modifier(BlockLead(gap: gap(at: item.position, in: blocks), role: textRole))
      }
      // The question stands at the end of the reply, wherever its fence was written.
      if !isStreaming, let ask, all.contains(where: { isReplacedByCard($0.block) }) {
        Group {
          switch ask {
          case .loading: ProgressView()
          case .card(let card): AskCard(model: card, showsSender: false, onOwnAnswer: onOwnAnswer)
          }
        }
        .padding(.top, blocks.isEmpty ? 0 : Theme.Spacing.cozy)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onChange(of: markdown) {
      if isStreaming, isBuffered { session.offer(markdown) }
    }
    .onChange(of: isStreaming) {
      session.restart()
    }
    .onDisappear { session.cancel() }
  }

  /// The first `iris-ask` fence shows nothing in place while its reply streams, and when the memo has an ask for it.
  private func isReplacedByCard(_ block: MessageBlock) -> Bool {
    guard case .ask(let index, _) = block, index == 0 else { return false }
    return isStreaming || ask != nil
  }

  private var currentBlocks: [IdentifiedBlock] {
    if let prepared { return prepared }
    guard isStreaming else { return MessageBlockCache.blocks(for: markdown).identified }
    return session.blocks(for: isBuffered ? nil : markdown, fallback: markdown)
  }

  /// Only a streaming reply has two text blocks in a row (chunks); a finished one is `cozy` between blocks as before. A text chunk that follows another one sits where the paragraph or heading above it would have put it inside one
  /// Textual view; every other block is `cozy` below the one before.
  private func gap(at position: Int, in blocks: [IdentifiedBlock]) -> BlockLead.Gap {
    guard position > 0 else { return .none }
    guard case .markdown(let text) = blocks[position].block, case .markdown = blocks[position - 1].block else {
      return .cozy
    }
    return .text(em: Self.spaceAbove(firstLineOf: text))
  }

  private static func spaceAbove(firstLineOf text: String) -> CGFloat {
    let line = text.drop { $0 == "\n" || $0 == " " }.prefix { $0 != "\n" }
    let hashes = line.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes), line.dropFirst(hashes).first.map({ $0 == " " || $0 == "\t" }) ?? true else {
      return IrisParagraphStyle.spaceAbove
    }
    return IrisHeadingStyle.spaceAbove(level: hashes)
  }

  /// What stands in the reply's column: a block, or several artifact previews that sit next to each other, which are one row of
  /// cards that scrolls sideways.
  struct LayoutItem: Identifiable {
    let id: String
    /// Where the item's first block is among the reply's blocks.
    let position: Int
    var blocks: [IdentifiedBlock]
  }

  /// `console` is the factory's Console: without it a factory card is its fence as code, never part of a row.
  static func layout(
    _ blocks: [IdentifiedBlock], artifacts: [ArtifactAsset.Key: ArtifactAsset], console: URL? = nil
  ) -> [LayoutItem] {
    func isPreview(_ block: MessageBlock) -> Bool {
      guard case .artifact(let kind, let index, let source) = block,
        let asset = artifacts[ArtifactAsset.Key(kind: kind, index: index)]
      else { return false }
      return !asset.isFactoryCard || FactoryPage.url(fence: source, console: console) != nil
    }
    var items: [LayoutItem] = []
    for (position, item) in blocks.enumerated() {
      if isPreview(item.block), let last = items.last?.blocks.last, isPreview(last.block) {
        items[items.count - 1].blocks.append(item)
      } else {
        items.append(LayoutItem(id: item.id, position: position, blocks: [item]))
      }
    }
    return items
  }

  @ViewBuilder private func view(for blocks: [IdentifiedBlock]) -> some View {
    if blocks.count > 1 {
      ArtifactPreviewRow(entries: blocks.compactMap(previewEntry), textRole: textRole)
    } else if let block = blocks.first?.block {
      view(for: block)
    }
  }

  private func previewEntry(_ item: IdentifiedBlock) -> ArtifactPreviewRow.Entry? {
    guard case .artifact(let kind, let index, let source) = item.block,
      let asset = artifacts[ArtifactAsset.Key(kind: kind, index: index)]
    else { return nil }
    return ArtifactPreviewRow.Entry(asset: asset, source: source)
  }

  @ViewBuilder private func view(for block: MessageBlock) -> some View {
    switch block {
    case .markdown(let text):
      MarkdownBlockView(text: text, textRole: textRole)
    case .table(let table):
      MarkdownTableView(table: table)
    case .mermaid(let index, let source):
      if let asset = mermaid[index] {
        MermaidImageView(asset: asset, onOpen: onOpenImage)
      } else {
        MarkdownBlockView(text: source, textRole: textRole)
      }
    case .ask(_, let source):
      MarkdownBlockView(text: source, textRole: textRole)
    case .artifact(let kind, let index, let source):
      ArtifactBlockView(
        kind: kind, source: source, asset: artifacts[ArtifactAsset.Key(kind: kind, index: index)], textRole: textRole)
    }
  }
}

/// The space above a block: none for the first, `cozy` after a table or diagram, and after another text chunk what Textual
/// puts above the chunk's first block in one view (a paragraph or heading, in ems of the body font).
private struct BlockLead: ViewModifier {
  enum Gap {
    case none, cozy
    case text(em: CGFloat)
  }

  let gap: Gap
  @ScaledMetric private var size: CGFloat
  @Environment(\.macTextScale) private var scale

  init(gap: Gap, role: Theme.TextRole) {
    self.gap = gap
    _size = ScaledMetric(wrappedValue: role.baseSize, relativeTo: role.textStyle)
  }

  func body(content: Content) -> some View {
    switch gap {
    case .none: content
    case .cozy: content.padding(.top, Theme.Spacing.cozy)
    case .text(let em): content.padding(.top, em * size * scale)
    }
  }
}

/// One Textual view: a chunk of a reply.
struct MarkdownBlockView: View {
  let text: String
  let textRole: Theme.TextRole

  var body: some View {
    let math = MathSpans.prepare(text)
    StructuredText(markdown: math ?? text, syntaxExtensions: math == nil ? [] : [.math])
      .textual.inlineStyle(.iris)
      .irisMarkdown()
      .textual.textSelection(.enabled)
      .textual.paragraphStyle(IrisParagraphStyle())
      .textual.listItemSpacing(IrisParagraphStyle.listItemSpacing)
      .irisThemeFont(textRole)
      .foregroundStyle(Theme.Ink.primary)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The streaming state of one view: what is published so far, when the next publish is due, and the incremental blocks. Only
/// a streaming view touches it. `shown` is the one observed value; the rest is bookkeeping read in `body` and the handlers.
@MainActor @Observable
private final class StreamSession {
  private(set) var shown: String?
  @ObservationIgnored private var buffer = StreamBuffer()
  @ObservationIgnored private var model = StreamingReplyModel()
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var latest = ""
  @ObservationIgnored private let clock = ContinuousClock()
  @ObservationIgnored private let origin = ContinuousClock.now

  private var now: Duration { origin.duration(to: clock.now) }

  /// `live` is the markdown to show right away (an unbuffered view); nil shows what was published, `fallback` before the
  /// first publish.
  func blocks(for live: String?, fallback: String) -> [IdentifiedBlock] {
    model.update(markdown: live ?? shown ?? fallback)
  }

  func offer(_ markdown: String) {
    latest = markdown
    switch buffer.offer(markdown, at: now) {
    case .publish(let text):
      pending?.cancel()
      pending = nil
      shown = text
    case .wait(let deadline):
      guard pending == nil else { return }
      let delay = deadline - now
      pending = Task { [weak self] in
        do { try await Task.sleep(for: delay) } catch { return }
        self?.flush()
      }
    }
  }

  private func flush() {
    pending = nil
    if case .publish(let text) = buffer.publish(latest, at: now) { shown = text }
  }

  func cancel() {
    pending?.cancel()
    pending = nil
  }

  /// Streaming started or stopped: forget what was published and kept.
  func restart() {
    cancel()
    shown = nil
    buffer = StreamBuffer()
    model = StreamingReplyModel()
  }
}

/// A block with an identity that survives the reply changing around it, so a loaded diagram is not handed to another block when
/// one is inserted above it: a Mermaid or artifact block is its fence index (the server's `ReplyBlock.index` /
/// `ReplyArtifact.index`), text and tables are numbered among their own kind.
struct IdentifiedBlock: Identifiable, Equatable {
  let id: String
  let block: MessageBlock
}

extension [MessageBlock] {
  var identified: [IdentifiedBlock] {
    var texts = 0
    var tables = 0
    return map { block in
      switch block {
      case .markdown:
        defer { texts += 1 }
        return IdentifiedBlock(id: "text-\(texts)", block: block)
      case .table:
        defer { tables += 1 }
        return IdentifiedBlock(id: "table-\(tables)", block: block)
      case .mermaid(let index, _):
        return IdentifiedBlock(id: "mermaid-\(index)", block: block)
      case .ask(let index, _):
        return IdentifiedBlock(id: "ask-\(index)", block: block)
      case .artifact(let kind, let index, _):
        return IdentifiedBlock(id: "artifact-\(kind.rawValue)-\(index)", block: block)
      }
    }
  }
}
