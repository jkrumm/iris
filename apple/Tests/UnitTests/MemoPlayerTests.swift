import AVFoundation
import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("MemoPlayer")
struct MemoPlayerTests {
  @Test("seeking clamps into the clip and skip-back rewinds ten seconds, never below the start")
  func seekAndSkipBack() {
    let player = MemoPlayer(duration: 38)
    player.seek(to: 25)
    #expect(player.position == 25)
    player.skipBack()
    #expect(player.position == 15)
    player.skipBack()
    player.skipBack()
    #expect(player.position == 0)
    player.seek(to: 500)
    #expect(player.position == 38)
    player.seek(to: -4)
    #expect(player.position == 0)
  }

  @Test("with nothing loaded it neither plays nor claims to")
  func nothingLoaded() async {
    let player = MemoPlayer(duration: 10)
    player.play()
    #expect(!player.isPlaying)
    #expect(!player.isLoaded)
    await player.load(nil)
    #expect(!player.isLoaded)
  }

  @Test("a loaded clip starts at zero and pauses cleanly")
  func loadedClip() async {
    let memo = MemoFactory.memo("p", audioSeconds: 3)
    let player = MemoPlayer(duration: 3)
    await player.load(FakeMediaSource().audio(for: memo))
    #expect(player.isLoaded)
    #expect(player.position == 0)
    player.play()
    #expect(player.isPlaying)
    player.pause()
    #expect(!player.isPlaying)
    player.teardown()
  }

  @Test("a periodic time observer is installed with the clip and removed on teardown, before and after playing")
  func observerLifecycle() async {
    let memo = MemoFactory.memo("p", audioSeconds: 3)
    let player = MemoPlayer(duration: 3)
    #expect(!player.isObserving)
    await player.load(FakeMediaSource().audio(for: memo))
    #expect(player.isObserving)

    player.play()
    player.teardown()
    #expect(!player.isObserving && !player.isLoaded && !player.isPlaying)
    player.teardown()
    #expect(!player.isObserving)

    await player.load(FakeMediaSource().audio(for: memo))
    #expect(player.isObserving)
    await player.load(nil)
    #expect(!player.isObserving)
  }

  @Test("the observer carries the position to the end of a short clip and stops the player there")
  func playsToTheEnd() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "iris-media-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let player = MemoPlayer(duration: 1)
    await player.load(FakeMediaSource(directory: directory).audio(for: MemoFactory.memo("end", audioSeconds: 1)))
    player.play()
    for _ in 0..<100 where player.isPlaying { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!player.isPlaying)
    #expect(player.position >= 0.9)
    player.teardown()
  }
}

@Suite("MemoMediaSource")
struct MemoMediaSourceTests {
  private let spoken = MemoSummary(headline: "h", detail: "d", spoken: "s")

  @Test("the fake writes a silent clip of the memo's length")
  func fakeClip() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "iris-media-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = FakeMediaSource(directory: directory)
    let request = try #require(source.audio(for: MemoFactory.memo("a", audioSeconds: 2)))
    let bytes = try Data(contentsOf: request.url)
    #expect(bytes.count == 44 + 2 * 8_000)
    #expect(bytes.prefix(4) == Data("RIFF".utf8))
    #expect(request.headers.isEmpty)
  }

  @Test("a typed memo has no recording; speech needs a reply")
  func availability() {
    let source = FakeMediaSource()
    #expect(source.audio(for: MemoFactory.memo("t", typed: true)) == nil)
    #expect(source.audio(for: MemoFactory.memo("r", state: .receiving)) == nil)
    #expect(source.speech(for: MemoFactory.memo("n")) == nil)
    #expect(source.speech(for: MemoFactory.memo("y", replyText: "ok")) != nil)
    #expect(source.speech(for: MemoFactory.memo("s", summary: spoken)) != nil)
  }

  @Test("a reply is speakable once the memo is notified, whichever source asks (Play, the intent, spoken replies)")
  func speakableRule() throws {
    let authenticated = AuthenticatedMediaSource(
      baseURL: try #require(URL(string: "https://example.com")), bearerToken: "token")
    let sources: [any MemoMediaSource] = [FakeMediaSource(), authenticated]
    for source in sources {
      for state in [MemoState.received, .acted, .summarized, .failed, .needsRoute] {
        #expect(source.speech(for: MemoFactory.memo("m", state: state, replyText: "ok")) == nil)
      }
      #expect(source.speech(for: MemoFactory.memo("m", state: .notified, replyText: "ok")) != nil)
    }
    #expect(MemoFactory.memo("m", state: .acted, replyText: "ok").isSpeakable == false)
  }

  @Test("the authenticated source points at the memo's media routes with the bearer token")
  func authenticated() throws {
    let source = AuthenticatedMediaSource(
      baseURL: try #require(URL(string: "https://example.com")), bearerToken: "token")
    let audio = try #require(source.audio(for: MemoFactory.memo("abc", state: .failed)))
    #expect(audio.url.absoluteString == "https://example.com/v1/memos/abc/audio")
    #expect(audio.headers == ["Authorization": "Bearer token"])
    #expect(audio.cacheName == "abc.audio.m4a" && audio.isReusable)
    let speech = try #require(source.speech(for: MemoFactory.memo("abc", replyText: "ok")))
    #expect(speech.url.path == "/v1/memos/abc/speech")
    #expect(speech.cacheName == "abc.speech.mp3" && !speech.isReusable)
    #expect(source.speech(for: MemoFactory.memo("abc")) == nil)
  }

  @Test("the authenticated source offers no recording for a finished memo, whose audio the server deleted")
  func noRecordingForNotified() throws {
    let source = AuthenticatedMediaSource(
      baseURL: try #require(URL(string: "https://example.com")), bearerToken: "token")
    #expect(source.audio(for: MemoFactory.memo("n", state: .notified)) == nil)
    #expect(source.audio(for: MemoFactory.memo("r", state: .receiving)) == nil)
    #expect(source.audio(for: MemoFactory.memo("t", typed: true)) == nil)
    for state in [MemoState.received, .acted, .summarized, .failed, .needsRoute] {
      #expect(source.audio(for: MemoFactory.memo("m", state: state)) != nil)
    }
  }

  @Test("a call has no recording, whichever source asks")
  func noRecordingForCall() throws {
    let authenticated = AuthenticatedMediaSource(
      baseURL: try #require(URL(string: "https://example.com")), bearerToken: "token")
    // `acted` for the authenticated source, which offers no `notified` memo's recording anyway.
    #expect(authenticated.audio(for: MemoFactory.memo("c", state: .acted, kind: "call")) == nil)
    #expect(FakeMediaSource().audio(for: MemoFactory.memo("c", kind: "call")) == nil)
    #expect(FakeMediaSource().audio(for: MemoFactory.memo("m")) != nil)
  }

  @Test("the speech request carries the variant as a query item and keeps each form in its own file")
  func speechVariants() throws {
    let source = AuthenticatedMediaSource(
      baseURL: try #require(URL(string: "https://example.com")), bearerToken: "token")
    let memo = MemoFactory.memo("abc", replyText: "ok")
    let server = try #require(source.speech(for: memo))
    #expect(server.url.absoluteString == "https://example.com/v1/memos/abc/speech")
    #expect(server.cacheName == "abc.speech.mp3")
    let summary = try #require(source.speech(for: memo, variant: .summary))
    #expect(summary.url.absoluteString == "https://example.com/v1/memos/abc/speech?variant=summary")
    #expect(summary.cacheName == "abc.speech.summary.mp3")
    let full = try #require(source.speech(for: memo, variant: .full))
    #expect(full.url.absoluteString == "https://example.com/v1/memos/abc/speech?variant=full")
    #expect(full.cacheName == "abc.speech.full.mp3")
    for request in [server, summary, full] {
      #expect(request.headers == ["Authorization": "Bearer token"] && !request.isReusable)
    }
    #expect(source.speech(for: MemoFactory.memo("abc"), variant: .full) == nil)
  }
}

private final class RecordingSession: PlaybackAudioSession {
  struct Refused: Error {}

  private(set) var activations = 0
  private(set) var deactivations = 0
  /// How many deactivations throw before one goes through.
  var refusals = 0

  func activate() throws { activations += 1 }

  func deactivate() throws {
    deactivations += 1
    if refusals > 0 {
      refusals -= 1
      throw Refused()
    }
  }
}

/// Wave 20 I1: a clip that was played hands the audio session back when playback is over, unless a take has the microphone.
@MainActor
@Suite("MemoPlayer audio session")
struct MemoPlayerSessionTests {
  private func loaded(_ session: RecordingSession) async -> MemoPlayer {
    let player = MemoPlayer(duration: 3, session: session)
    await player.load(FakeMediaSource().audio(for: MemoFactory.memo("p", audioSeconds: 3)))
    return player
  }

  @Test("playing claims the session once, tearing down gives it back")
  func teardownReleases() async {
    let session = RecordingSession()
    let player = await loaded(session)
    player.play()
    #expect(session.activations == 1 && session.deactivations == 0)
    player.pause()
    #expect(session.deactivations == 0, "a pause keeps the session: the clip resumes")
    player.teardown()
    player.teardown()
    #expect(session.deactivations == 1, "once, however often it is torn down")
  }

  @Test("a deactivation the system refuses is retried by the next release")
  func refusedReleaseIsRetried() async {
    let session = RecordingSession()
    session.refusals = 1
    let player = await loaded(session)
    player.play()
    player.teardown()
    #expect(session.deactivations == 1, "it tried, and was refused")
    player.teardown()
    #expect(session.deactivations == 2, "the claim was kept, so it tries again")
    player.teardown()
    #expect(session.deactivations == 2, "and stops once it went through")
  }

  @Test("a clip that never played never touches the session")
  func unplayedClipLeavesTheSessionAlone() async {
    let session = RecordingSession()
    let player = await loaded(session)
    player.teardown()
    #expect(session.activations == 0 && session.deactivations == 0)
  }

  @Test("a player the system pauses reads as paused and keeps the session for a resume")
  func systemPause() async throws {
    let session = RecordingSession()
    let player = await loaded(session)
    player.play()
    try #require(player.underlyingPlayer).pause()
    #expect(await waitForCondition(seconds: 10) { !player.isPlaying })
    #expect(session.deactivations == 0)
    player.teardown()
    #expect(session.deactivations == 1)
  }

  @Test("the end of a clip gives the session back")
  func endOfClipReleases() async {
    let directory = FileManager.default.temporaryDirectory.appending(path: "iris-media-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = RecordingSession()
    let player = MemoPlayer(duration: 1, session: session)
    await player.load(FakeMediaSource(directory: directory).audio(for: MemoFactory.memo("end", audioSeconds: 1)))
    player.play()
    #expect(await waitForCondition(seconds: 20) { !player.isPlaying && session.deactivations == 1 })
    player.teardown()
    #expect(session.deactivations == 1)
  }

  @Test("while a take holds the microphone the session is not given back")
  func takeKeepsTheSession() async {
    let session = RecordingSession()
    let player = await loaded(session)
    var capturing = false
    player.captureActive = { capturing }
    player.play()
    capturing = true
    player.teardown()
    #expect(session.deactivations == 0)
  }

  @Test("loading the next clip over a playing one keeps the session through the swap")
  func replacingAClipKeepsTheSession() async {
    let session = RecordingSession()
    let player = await loaded(session)
    player.play()
    await player.load(FakeMediaSource().audio(for: MemoFactory.memo("q", audioSeconds: 3)))
    #expect(session.deactivations == 0)
    player.teardown()
    #expect(session.deactivations == 1)
  }
}
