import Foundation
import Observation

/// Where a picture goes once it is prepared, when something other than the send of a draft takes it: a take in progress queues it
/// at once, so it uploads while the take is still recording.
@MainActor
public protocol AttachmentSink: AnyObject {
  /// `false` when the picture could not be taken (the queue is closed, the take is over): it is not shown then.
  func attach(_ picture: PreparedPicture) async -> Bool
  /// The user removed a picture that `attach` took.
  func detach(_ picture: PreparedPicture) async
}

/// The pictures of a draft: a composer, a reply bar, a take. They are picked, pasted or dropped as bytes, reduced on the device and
/// shown as thumbnails with a remove button; the send takes them along (`take()`), and puts them back when the send did not go out
/// (`restore(_:)`). With a `sink` each picture goes to it as soon as it is ready.
@MainActor
@Observable
public final class AttachmentTray {
  /// What the user is told when a picture did not make it in.
  public enum Notice: Equatable, Sendable {
    /// The memo already has the most pictures it can carry.
    case limitReached
    /// The bytes are no picture Iris can read.
    case unreadable
    /// The sink did not take it: the picture is gone and has to be added again.
    case notAdded
  }

  public private(set) var pictures: [PreparedPicture] = []
  /// Pictures being reduced, counted against the limit so a quick second pick cannot overshoot it.
  public private(set) var preparing = 0
  public private(set) var notice: Notice?
  @ObservationIgnored public weak var sink: (any AttachmentSink)?
  /// The pictures a sink took: they are queued already, whatever the tray shows.
  @ObservationIgnored private var queued: Set<UUID> = []

  @ObservationIgnored private let reduce: @Sendable (Data) async -> PreparedPicture?

  public init() { reduce = Self.prepare }

  /// A test holds the reduction open, to look at the tray while a picture is still being reduced.
  init(reduce: @escaping @Sendable (Data) async -> PreparedPicture?) { self.reduce = reduce }

  public var isEmpty: Bool { pictures.isEmpty && preparing == 0 }
  public var canAdd: Bool { pictures.count + preparing < CreateTextMemoRequest.maxImages }
  public var count: Int { pictures.count }

  /// Reduces `data` and adds the picture; the notice says what went wrong.
  public func add(_ data: Data) async {
    guard canAdd else {
      notice = .limitReached
      return
    }
    notice = nil
    preparing += 1
    let prepared = await reduce(data)
    preparing -= 1
    guard let prepared else {
      notice = .unreadable
      return
    }
    if let sink {
      guard await sink.attach(prepared) else {
        notice = .notAdded
        return
      }
      queued.insert(prepared.id)
    }
    pictures.append(prepared)
  }

  /// Adds the pictures a picker answered, in order; the limit cuts the rest off with its notice.
  public func add(contentsOf datas: [Data]) async {
    await addPick(datas) { $0 }
  }

  /// One pick of several items, each loaded in turn (`nil`: it gave no data). A pick with any item that did not make it in ends
  /// with that notice, which the next item's add would otherwise clear.
  public func addPick<Item>(_ items: [Item], load: @MainActor (Item) async -> Data?) async {
    var failed: Notice?
    for item in items {
      guard let data = await load(item) else {
        failed = failed ?? .unreadable
        continue
      }
      await add(data)
      // A refused picture is gone from the tray, so its notice wins over an unreadable item's.
      if notice == .notAdded || (notice == .unreadable && failed == nil) { failed = notice }
    }
    if let failed { notice = failed }
  }

  public func remove(_ id: UUID) async {
    guard let index = pictures.firstIndex(where: { $0.id == id }) else { return }
    let picture = pictures.remove(at: index)
    if queued.remove(picture.id) != nil { await sink?.detach(picture) }
  }

  /// The pictures for the send, which empties the tray.
  public func take() -> [PreparedPicture] {
    defer {
      pictures = []
      queued = []
      notice = nil
    }
    return pictures
  }

  /// The take is over: the pictures its sink queued went with it and leave the tray. A picture added before the take could take it
  /// (the microphone was still starting) stays, for the next send.
  public func finishQueued() {
    pictures.removeAll { queued.contains($0.id) }
    queued = []
    notice = nil
  }

  /// Puts pictures back that did not go out: in front of anything added since, up to the limit.
  public func restore(_ restored: [PreparedPicture]) {
    pictures = Array((restored + pictures).prefix(CreateTextMemoRequest.maxImages))
  }

  public func dismissNotice() { notice = nil }

  /// `@concurrent`: reducing a 48 MP photo must not stay on the main actor.
  @concurrent
  private static func prepare(_ data: Data) async -> PreparedPicture? {
    PictureReducer.prepare(data)
  }
}
