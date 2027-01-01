import Foundation
import IrisCore
import SwiftUI
import Testing

@testable import IrisUI

#if os(macOS)
  /// A pin's host that asks to open once it is on screen, as a tap on the card's Open does.
  private struct OpeningHost: View {
    let content: InlineArtifact
    @State private var opens = false
    var body: some View {
      InlineArtifactHost(
        artifact: content, memoID: "pin", assetID: "wiring", style: .island(heading: "Wiring"), opens: $opens
      )
      .task { opens = true }
    }
  }
#endif

@Suite("Agent cards")
struct AgentCardsTests {
  private let locale = Locale(identifier: "en_US")
  private let now = AskSamples.now

  @Test("an age is never finer than a minute and counts up")
  func age() {
    #expect(AgentsText.age(now.addingTimeInterval(-5), now: now, locale: locale) == "1 min. ago")
    #expect(AgentsText.age(now.addingTimeInterval(-240), now: now, locale: locale) == "4 min. ago")
    #expect(AgentsText.age(now.addingTimeInterval(-3 * 3600), now: now, locale: locale) == "3 hr. ago")
  }

  @Test("an age in German reads vor 4 Min.")
  func ageGerman() {
    #expect(AgentsText.age(now.addingTimeInterval(-240), now: now, locale: Locale(identifier: "de_DE")) == "vor 4 Min.")
  }

  @Test("a time of today is the clock, another day adds the date")
  func clock() {
    let later = Date(timeIntervalSince1970: 1_797_444_000)  // 2026-12-16T18:00:00Z
    let tomorrow = later.addingTimeInterval(86_400)
    #expect(AgentsText.clock(later, now: now, locale: Locale(identifier: "de_DE"), timeZone: .gmt) == "18:00")
    #expect(AgentsText.clock(tomorrow, now: now, locale: Locale(identifier: "de_DE"), timeZone: .gmt).contains("18:00"))
    #expect(AgentsText.clock(tomorrow, now: now, locale: Locale(identifier: "de_DE"), timeZone: .gmt) != "18:00")
  }

  @Test("an attachment becomes a file the artifact views read: a document as text, a spec as JSON")
  func inlineFile() throws {
    let document = try #require(
      InlineArtifactFile(AskSamples.releaseNotes, memoID: "ask-1", assetID: "attachment"))
    #expect(document.asset.kind == .doc && document.asset.format == .markdown)
    #expect(document.asset.title == "Release notes")
    #expect(String(bytes: document.data, encoding: .utf8) == document.source)

    let content = try #require(PinSamples.fresh.content)
    let show = try #require(InlineArtifactFile(content, memoID: "pin", assetID: "agents-1"))
    #expect(show.asset.kind == .show && show.asset.ref == ReplyAssetRef(memoID: "pin", assetID: "agents-1"))
    let object = try JSONSerialization.jsonObject(with: show.data) as? [String: Any]
    #expect(object?["type"] as? String == "stat")
  }

  @Test("a pin's Open seeds the screen's store before the window opens, so the window finds the content")
  @MainActor
  func openSeedsHostStore() async throws {
    let pin = PinSamples.fresh
    let request = try #require(PinCard.viewerRequest(for: pin))
    let content = try #require(pin.content)
    let file = try #require(InlineArtifactFile(content, memoID: "pin", assetID: request.asset.ref.assetID))
    let store = ArtifactStore(loader: InlineAssetLoader())
    var opened: [ArtifactViewerRequest] = []
    var heldWhenOpened: ArtifactStore.Phase?
    let opener = InlineArtifactHost.opener(
      seeding: file, into: store,
      then: OpenArtifactAction { request in
        opened.append(request)
        heldWhenOpened = store.phase(for: request.asset.ref)
      })

    opener(request)

    #expect(opened == [request])
    #expect(heldWhenOpened == .loaded(file.data))
    #expect(String(bytes: file.data, encoding: .utf8) == request.source)
  }

  #if os(macOS)
    @Test("a pin's host in a screen whose Open is a window seeds that screen's store when it opens")
    @MainActor
    func hostSeedsScreenStore() async throws {
      let content = try #require(PinSamples.fresh.content)
      let screenStore = ArtifactStore(loader: InlineAssetLoader())
      var opened: [ArtifactViewerRequest] = []
      let hosting = HostingMeasure()
      hosting.show(
        OpeningHost(content: content)
          .environment(\.artifactStore, screenStore)
          .environment(\.openArtifact, OpenArtifactAction { opened.append($0) }))
      let deadline = Date(timeIntervalSinceNow: 5)
      while opened.isEmpty, Date() < deadline { hosting.spinRunLoop() }

      let request = try #require(opened.first)
      let file = try #require(InlineArtifactFile(content, memoID: "pin", assetID: "wiring"))
      #expect(request.asset.ref == file.asset.ref)
      #expect(screenStore.phase(for: request.asset.ref) == .loaded(file.data))
    }
  #endif

  @Test("a request for another ref seeds nothing")
  @MainActor
  func openOtherRefSeedsNothing() throws {
    let file = try #require(InlineArtifactFile(AskSamples.releaseNotes, memoID: "ask-1", assetID: "attachment"))
    let store = ArtifactStore(loader: InlineAssetLoader())
    var otherAsset = file.asset
    otherAsset.ref = ReplyAssetRef(memoID: "m", assetID: "x")
    let other = ArtifactViewerRequest(asset: otherAsset, source: "x")
    InlineArtifactHost.opener(seeding: file, into: store, then: OpenArtifactAction { _ in })(other)
    #expect(store.phase(for: file.asset.ref) == .loading)
    #expect(store.phase(for: other.asset.ref) == .loading)
  }

  @Test("a context's inline Markdown keeps its bold and drops the markers")
  @MainActor
  func contextInline() {
    let text = AskContextText.inline("All checks are green. The release changes the **upload retry**.")
    #expect(String(text.characters) == "All checks are green. The release changes the upload retry.")
  }

  @Test("a folded context has no blank line and shows a list item as a bullet")
  @MainActor
  func contextFolded() {
    let folded = AskContextText.folded("Intro.\n\n- one\n  * two\n1. three")
    #expect(folded == "Intro.\n• one\n• two\n1. three")
  }
}
