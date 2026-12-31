import Testing

@testable import IrisCore

@MainActor
@Suite("JoinedLoad", .timeLimit(.minutes(1)))
struct JoinedLoadTests {
  /// Loads that answer only when the test says so.
  @MainActor
  private final class Source {
    let loads = JoinedLoad<String, Int>()
    private(set) var started = 0
    private(set) var cancelled: [Int] = []
    private var gates: [Int: AsyncStream<Void>.Continuation] = [:]

    func load(_ key: String = "a", joins: Bool = true) -> Task<Int, Never> {
      Task {
        await loads.value(for: key, joins: joins) {
          started += 1
          let number = started
          let (stream, gate) = AsyncStream<Void>.makeStream()
          gates[number] = gate
          return {
            for await _ in stream {}
            if Task.isCancelled { self.cancelled.append(number) }
            return number
          }
        }
      }
    }

    func answer(_ number: Int) { gates[number]?.finish() }
  }

  /// Lets what the main actor has queued run.
  private func settle() async {
    for _ in 0..<50 { await Task.yield() }
  }

  @Test("equal keys share one load; another key or a caller that does not join starts its own")
  func joining() async {
    let source = Source()
    let first = source.load()
    let second = source.load()
    await settle()
    #expect(source.started == 1)
    let other = source.load("b")
    await settle()
    let fresh = source.load("b", joins: false)
    await settle()
    let late = source.load("b")
    await settle()
    #expect(source.started == 3)
    for number in 1...3 { source.answer(number) }
    #expect(await [first.value, second.value, other.value, fresh.value, late.value] == [1, 1, 2, 3, 3])
  }

  @Test("a load that is over is not joined, nor one that was forgotten")
  func overAndForgotten() async {
    let source = Source()
    let first = source.load()
    await settle()
    source.answer(1)
    _ = await first.value
    let second = source.load()
    await settle()
    source.loads.forget()
    let third = source.load()
    await settle()
    #expect(source.started == 3)
    source.answer(2)
    source.answer(3)
    #expect(await [second.value, third.value] == [2, 3])
  }

  @Test("a cancelled caller leaves the load to the others; one nobody waits for is cancelled")
  func cancelling() async {
    let source = Source()
    let first = source.load()
    let second = source.load()
    await settle()
    first.cancel()
    await settle()
    #expect(source.cancelled.isEmpty)
    source.answer(1)
    #expect(await second.value == 1)
    #expect(source.cancelled.isEmpty)

    let alone = source.load()
    await settle()
    alone.cancel()
    #expect(await alone.value == 2)
    #expect(source.cancelled == [2])
  }
}
