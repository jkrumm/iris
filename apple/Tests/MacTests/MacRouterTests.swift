import Foundation
import IrisCore
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac links")
struct MacRouterTests {
  private final class Log {
    var results: [String] = []
  }

  private let log = Log()

  private func makeRoot(ready: Bool = true) -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster())
    root.router.report = { [log] in log.results.append("\($0):\($1)") }
    if ready { root.router.ready() }
    return root
  }

  private func link(_ memoID: String, _ focus: ComposerFocus = .none) -> URL {
    ConversationLink(memoID: memoID, focus: focus).url
  }

  /// The loaded sample memos, and one of them that has a conversation to reply into.
  private func threadedMemo(_ root: MacCompositionRoot) async throws -> Memo {
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    return try #require(root.history.memos.first { $0.threadId != nil && !$0.isDeleted })
  }

  @Test("a link selects the memo and asks for the window")
  func opens() {
    let root = makeRoot()
    root.router.open([link("one")])
    #expect(root.selectedMemoID == "one" && root.windowRequest == 1)
    #expect(log.results == ["link:opened"])
  }

  @Test("a link before the menu-bar label is there is opened once afterwards, the newest one")
  func heldUntilReady() {
    let root = makeRoot(ready: false)
    root.router.open([link("one"), link("two")])
    #expect(root.selectedMemoID == nil && root.windowRequest == 0)
    root.router.ready()
    root.router.ready()
    #expect(root.selectedMemoID == "two" && root.windowRequest == 1)
  }

  private func activity(serverKey: String) -> NSUserActivity {
    let activity = NSUserActivity(activityType: ConversationActivity.type)
    ConversationActivity(memoID: "one", serverKey: serverKey).write(to: activity)
    return activity
  }

  @Test("a Handoff activity opens the conversation, also when it started the app")
  func handoff() {
    let root = makeRoot(ready: false)
    #expect(root.continueActivity(activity(serverKey: "fake")))
    #expect(root.selectedMemoID == nil)
    root.router.ready()
    #expect(root.selectedMemoID == "one" && root.windowRequest == 1)
    #expect(log.results == ["handoff:opened"])
  }

  @Test("a Handoff activity of another server opens the window and says so, no conversation")
  func handoffOfAnotherServer() {
    let root = makeRoot(ready: false)
    #expect(root.continueActivity(activity(serverKey: "ffffff")))
    root.router.ready()
    #expect(root.selectedMemoID == nil && root.windowRequest == 1)
    #expect(root.windowHistory.toast?.message == "This conversation is on another server.")
    #expect(log.results == ["handoff:other_server"])
  }

  @Test("only a memo the window has read is offered to the other device")
  func offered() async throws {
    let root = makeRoot()
    root.windowDidAppear()
    #expect(root.handoff(for: root.detailModel(for: "one")) == nil)
    let memo = try await threadedMemo(root)
    #expect(root.handoff(for: root.detailModel(for: memo.id))?.memoID == memo.id)
  }

  @Test("another activity is not taken")
  func foreignActivity() {
    let root = makeRoot()
    #expect(!root.continueActivity(NSUserActivity(activityType: "com.example.other")))
    #expect(log.results.isEmpty)
  }

  @Test("from Agents the list comes back")
  func leavesAgents() {
    let root = makeRoot()
    root.scope = .agents
    root.router.open([link("one")])
    #expect(root.scope == .chats)
  }

  @Test("with no connection a link opens onboarding and is dropped")
  func noConnection() {
    let store = InMemoryCredentialStore()
    let root = MacCompositionRoot(
      arguments: [], credentials: store, log: MacTelemetry.makeDeviceLog(fake: true, credentials: store))
    root.router.report = { [log] in log.results.append("\($0):\($1)") }
    root.router.ready()
    root.router.open([link("one", .voice)])
    #expect(root.onboardingRequest == 1 && root.windowRequest == 0 && root.selectedMemoID == nil)
    #expect(!root.recording.isVisible && log.results == ["link:not_configured"])
  }

  @Test("a change to another server drops a waiting link")
  func serverChangeDrops() throws {
    let root = makeRoot(ready: false)
    for url in ["https://iris.example.com", "https://other.example.com"] {
      if url.contains("other") { root.router.open([link("one")]) }
      root.connectionForm.urlText = url
      root.connectionForm.tokenText = "token"
      root.connectionForm.save()
    }
    root.router.ready()
    #expect(root.selectedMemoID == nil && root.windowRequest == 0)
  }

  @Test("keyboard focus asks for the reply field")
  func keyboard() {
    let root = makeRoot()
    root.router.open([link("one", .keyboard)])
    #expect(root.focus.pending?.target == .composer && root.focus.pending?.memoID == "one")
    #expect(!root.recording.isVisible)
    #expect(log.results == ["link:opened"])
  }

  @Test("voice focus starts a take in the memo's conversation")
  func voice() async throws {
    let root = makeRoot()
    let memo = try await threadedMemo(root)
    root.router.open([link(memo.id, .voice)])
    await root.router.voiceReply?.value
    await root.recording.settled()
    #expect(root.recording.isRecording)
    #expect(root.fakeTake?.startedThreadIDs == [memo.threadId])
    #expect(log.results == ["link:voice"])
  }

  @Test("voice during a running take stops nothing")
  func voiceDuringTake() async throws {
    let root = makeRoot()
    let memo = try await threadedMemo(root)
    root.recording.toggle(mode: .transcribe)
    await root.recording.settled()
    root.router.open([link(memo.id, .voice)])
    await root.router.voiceReply?.value
    await root.recording.settled()
    #expect(root.recording.isRecording && root.fakeTake?.calls == ["start"])
    #expect(log.results == ["link:take_running"])
  }

  @Test("voice for a memo that cannot be read takes the keyboard and starts no take")
  func voiceReadFails() async {
    let root = makeRoot()
    await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .memo)
    root.router.open([link("one", .voice)])
    await root.router.voiceReply?.value
    #expect(root.focus.pending?.target == .composer && root.focus.pending?.memoID == "one")
    #expect(!root.recording.isVisible)
    #expect(log.results == ["link:read_failed"])
  }

  @Test("voice on a transcript starts no Hermes take in its thread")
  func voiceOnTranscript() async throws {
    let root = makeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let memo = try #require(root.history.memos.first { $0.mode == .transcribe && $0.threadId != nil })
    root.router.open([link(memo.id, .voice)])
    await root.router.voiceReply?.value
    #expect(!root.recording.isVisible && log.results == ["link:no_thread"])
  }

  @Test("an unknown link changes nothing and is logged")
  func unknown() throws {
    let root = makeRoot()
    root.router.open([try #require(URL(string: "iris://elsewhere/one"))])
    #expect(root.selectedMemoID == nil && root.windowRequest == 0 && root.onboardingRequest == 0)
    #expect(log.results == ["link:unknown_url"])
  }

  @Test("the shot link goes to the live shots, with no route of its own")
  func shot() throws {
    let root = makeRoot()
    var shots: [URL] = []
    root.router.openShot = { shots.append($0) }
    let url = try #require(URL(string: "iris://debug/shot"))
    root.router.open([url])
    #expect(shots == [url] && root.windowRequest == 0 && log.results.isEmpty)
  }
}
