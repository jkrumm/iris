import Foundation
import Synchronization
import Testing

@testable import IrisCore

/// Polls until `condition` holds, but never forever.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + .seconds(10)
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return condition()
}

/// A client's event streams, one per connection, fed by the test.
@MainActor
private final class Streams {
  private(set) var opened: [AsyncThrowingStream<ServerEvent, any Error>.Continuation] = []
  private(set) var drops: [Bool] = []
  private(set) var events = 0
  private(set) var polls = 0
  var isVisible = true

  func open() -> AsyncThrowingStream<ServerEvent, any Error> {
    let (stream, continuation) = AsyncThrowingStream<ServerEvent, any Error>.makeStream()
    opened.append(continuation)
    return stream
  }

  func follow(_ feed: LiveFeed) -> Task<Void, Never> {
    Task {
      await feed.run(
        events: { self.open() }, onEvent: { _ in self.events += 1 },
        onDrop: { _, wasLive in self.drops.append(wasLive) })
    }
  }

  func poll(_ feed: LiveFeed) -> Task<Void, Never> {
    Task { await feed.pollWhileDown(isVisible: { self.isVisible }, poll: { self.polls += 1 }) }
  }
}

@MainActor
@Suite("LiveFeed")
struct LiveFeedTests {
  private let clock = ManualClock()

  @Test("a silent stream is replaced at once, any other drop after three seconds")
  func silentAndDropped() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    streams.opened[0].yield(.ready)
    #expect(await eventually { feed.isLive })

    streams.opened[0].finish(throwing: APIError.transport(.timedOut))
    #expect(await eventually { streams.opened.count == 2 })
    #expect(feed.downSince != nil && feed.heardAt != nil && streams.drops == [true])

    streams.opened[1].finish(throwing: APIError.transport(.networkConnectionLost))
    #expect(await eventually { clock.waits == [.seconds(3)] })
    #expect(streams.opened.count == 2)
    clock.advance(by: .seconds(3))
    #expect(await eventually { streams.opened.count == 3 })
    running.cancel()
    await running.value
  }

  @Test("two triggers make one reconnect of a live stream, and a connecting attempt is left alone")
  func triggersShareOneAttempt() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    feed.reconnect()
    streams.opened[0].yield(.ready)
    #expect(await eventually { feed.isLive })

    feed.reconnect()
    feed.reconnect()
    #expect(await eventually { streams.opened.count == 2 })
    feed.reconnect()
    streams.opened[1].yield(.ready)
    #expect(await eventually { feed.isLive && feed.downSince == nil })
    #expect(streams.opened.count == 2 && streams.drops.isEmpty)
    running.cancel()
    await running.value
  }

  @Test("a trigger cuts a waiting retry short")
  func triggerSkipsTheWait() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    streams.opened[0].finish(throwing: APIError.transport(.notConnectedToInternet))
    #expect(await eventually { !clock.waits.isEmpty })
    feed.reconnect()
    #expect(await eventually { streams.opened.count == 2 })
    running.cancel()
    await running.value
  }

  @Test("polling runs every five seconds while no stream is live and someone looks, and stops when it is live again")
  func polling() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let polling = streams.poll(feed)
    #expect(await eventually { clock.waits == [.seconds(5)] })
    clock.advance(by: .seconds(5))
    #expect(await eventually { streams.polls == 1 && !clock.waits.isEmpty })

    streams.isVisible = false
    clock.advance(by: .seconds(5))
    #expect(await eventually { !clock.waits.isEmpty })
    #expect(streams.polls == 1)

    streams.isVisible = true
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    streams.opened[0].yield(.ready)
    #expect(await eventually { feed.isLive })
    clock.advance(by: .seconds(5))
    #expect(await eventually { feed.parkedPollers == 1 })
    #expect(streams.polls == 1 && clock.waits.isEmpty)
    running.cancel()
    polling.cancel()
    await running.value
    await polling.value
  }

  @Test("a live stream asks for no sleep, and a lost one is polled every five seconds again")
  func noSleepWhileLive() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    streams.opened[0].yield(.ready)
    #expect(await eventually { feed.isLive })
    let polling = streams.poll(feed)
    #expect(await eventually { feed.parkedPollers == 1 })
    clock.advance(by: .seconds(3600))
    #expect(clock.waits.isEmpty && streams.polls == 0)

    streams.opened[0].finish(throwing: APIError.transport(.networkConnectionLost))
    #expect(await eventually { clock.waits == [.seconds(3), .seconds(5)] })
    clock.advance(by: .seconds(5))
    #expect(await eventually { streams.polls == 1 })
    polling.cancel()
    running.cancel()
    await polling.value
    await running.value
  }

  @Test("cancelling a poller that waits out a live stream ends it")
  func cancelWhileLive() async {
    let feed = LiveFeed(clock: clock)
    let streams = Streams()
    let running = streams.follow(feed)
    #expect(await eventually { streams.opened.count == 1 })
    streams.opened[0].yield(.ready)
    #expect(await eventually { feed.isLive })
    let polling = streams.poll(feed)
    #expect(await eventually { feed.parkedPollers == 1 })
    polling.cancel()
    await polling.value
    #expect(feed.parkedPollers == 0)
    running.cancel()
    await running.value
  }

  @Test("an event stream that says nothing for 25 s fails as timed out", .timeLimit(.minutes(1)))
  func watchdog() async {
    let clock = ManualClock()
    let server = StubServer { _ in
      StubResponse(
        status: 200, headers: ["Content-Type": "text/event-stream"], chunks: [Data("event: ready\ndata: {}\n\n".utf8)],
        staysOpen: true)
    }
    let client = URLSessionAPIClient(
      baseURL: server.baseURL(), bearerToken: "test-token", session: server.makeSession(), clock: clock)
    var received: [ServerEvent] = []
    var failure: (any Error)?
    let reading = Task {
      do {
        for try await event in client.events() { received.append(event) }
      } catch {
        failure = error
      }
    }
    #expect(await eventually { received == [.ready] })
    clock.advance(by: .seconds(24))
    #expect(await eventually { clock.waits == [.seconds(1)] }, "one second is left of the 25")
    #expect(failure == nil)
    clock.advance(by: .seconds(2))
    await reading.value
    #expect(failure as? APIError == .transport(.timedOut))
  }

  @Test("a byte on the event stream starts the 25 s again", .timeLimit(.minutes(1)))
  func aByteRestartsTheWatchdog() async {
    let clock = ManualClock()
    let event = Data("event: ready\ndata: {}\n\n".utf8)
    let (later, sender) = AsyncStream<Data>.makeStream()
    let server = StubServer { _ in
      StubResponse(
        status: 200, headers: ["Content-Type": "text/event-stream"], chunks: [event], staysOpen: true, later: later)
    }
    let client = URLSessionAPIClient(
      baseURL: server.baseURL(), bearerToken: "test-token", session: server.makeSession(), clock: clock)
    var received: [ServerEvent] = []
    let reading = Task {
      for try await event in client.events() { received.append(event) }
    }
    #expect(await eventually { received.count == 1 && clock.waits == [.seconds(25)] })
    clock.advance(by: .seconds(24))
    sender.yield(event)
    #expect(await eventually { received.count == 2 })
    clock.advance(by: .seconds(2))
    #expect(await eventually { clock.waits == [.seconds(23)] }, "25 s from the second event, two of them gone")
    sender.finish()
    reading.cancel()
    _ = await reading.result
  }

  @Test("wake, app active and a change of the network path each trigger a reconnect")
  func systemTriggers() async {
    let center = NotificationCenter()
    let wake = Notification.Name("wake")
    let active = Notification.Name("active")
    let (paths, path) = AsyncStream<NetworkPath>.makeStream()
    var count = 0
    let triggers = ReconnectTriggers.stream(notifications: [(center, wake), (center, active)], paths: paths)
    let counting = Task { for await _ in triggers { count += 1 } }

    center.post(name: wake, object: nil)
    #expect(await eventually { count == 1 })
    center.post(name: active, object: nil)
    #expect(await eventually { count == 2 })

    // The first path and an unchanged one say nothing, nor does losing the network.
    path.yield(NetworkPath(isUsable: true, interfaces: ["en0"]))
    path.yield(NetworkPath(isUsable: true, interfaces: ["en0"]))
    path.yield(NetworkPath(isUsable: false, interfaces: []))
    path.yield(NetworkPath(isUsable: true, interfaces: ["en0"]))
    #expect(await eventually { count == 3 })
    path.yield(NetworkPath(isUsable: true, interfaces: ["en0", "utun4"]))
    #expect(await eventually { count == 4 })
    counting.cancel()
  }
}
