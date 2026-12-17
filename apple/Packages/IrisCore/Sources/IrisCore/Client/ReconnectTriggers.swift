import Foundation
import Network

/// What the network path looks like, as far as a reconnect cares.
public struct NetworkPath: Equatable, Sendable {
  public var isUsable: Bool
  public var interfaces: [String]

  public init(isUsable: Bool, interfaces: [String]) {
    self.isUsable = isUsable
    self.interfaces = interfaces
  }
}

/// The moments to reconnect at once, for ``LiveFeed/reconnect()``: any of the named notifications (wake, app active) and a
/// change of the network path to a usable one.
public enum ReconnectTriggers {
  public static func stream(
    notifications: [(center: NotificationCenter, name: Notification.Name)], paths: AsyncStream<NetworkPath>
  ) -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observers = notifications.map { center, name in
      (center, center.addObserver(forName: name, object: nil, queue: nil) { _ in continuation.yield() })
    }
    let watching = Task {
      var last: NetworkPath?
      for await path in paths {
        // The first path is where the app starts, not a change.
        if let last, path != last, path.isUsable { continuation.yield() }
        last = path
      }
    }
    // The tokens are only handed back to `removeObserver`, which is thread safe, once.
    nonisolated(unsafe) let tokens = observers
    continuation.onTermination = { _ in
      watching.cancel()
      for (center, token) in tokens { center.removeObserver(token) }
    }
    return stream
  }

  /// The system's path monitor.
  public static func systemPaths() -> AsyncStream<NetworkPath> {
    AsyncStream(bufferingPolicy: .unbounded) { continuation in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in
        continuation.yield(
          NetworkPath(isUsable: path.status == .satisfied, interfaces: path.availableInterfaces.map(\.name)))
      }
      continuation.onTermination = { _ in monitor.cancel() }
      monitor.start(queue: DispatchQueue(label: "com.jkrumm.iris.path"))  // l10n:ignore queue label
    }
  }
}
