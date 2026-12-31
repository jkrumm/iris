/// The one load of a list that is running, so callers who ask for the same thing at the same time send one request. The load is a
/// task of its own: a caller that is cancelled leaves it running for the others, and it is cancelled when nobody waits any more.
@MainActor
public final class JoinedLoad<Key: Equatable, Value: Sendable> {
  @MainActor
  private final class Request {
    let key: Key
    var task: Task<Value, Never>?
    var waiters = 0

    init(key: Key) { self.key = key }
  }

  private var running: Request?

  public init() {}

  /// The value of the running load when `joins` and its key is `key`, else of a new one, which is then the running one.
  /// - Parameter start: Called only for a new load, at once: what it does before it returns happens before anything else runs.
  ///   What it returns is the load itself.
  public func value(for key: Key, joins: Bool, start: () -> @MainActor () async -> Value) async -> Value {
    let request: Request
    let task: Task<Value, Never>
    if joins, let running, running.key == key, let current = running.task {
      request = running
      task = current
    } else {
      let load = start()
      let new = Request(key: key)
      running = new
      request = new
      // Cleared by the task itself: a caller that comes after the answer never joins a load that is over.
      task = Task {
        let value = await load()
        if running === new { running = nil }
        return value
      }
      new.task = task
    }
    request.waiters += 1
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      Task { @MainActor in self.leave(request) }
    }
  }

  /// Nobody joins the running load from here on: what it was started for is gone. It runs on for those who wait.
  public func forget() {
    running = nil
  }

  private func leave(_ request: Request) {
    request.waiters -= 1
    guard request.waiters == 0 else { return }
    request.task?.cancel()
    if running === request { running = nil }
  }
}
