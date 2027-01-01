import Foundation
import IrisCore

/// What a link or a clicked banner asks the Mac app for.
enum MacRoute: Equatable {
  /// `iris://memo/<id>[?focus=keyboard|voice]`.
  case conversation(ConversationLink)
  /// Handoff brought a conversation of a server this Mac is not connected to.
  case otherServer
  /// `iris://record?to=factory…`.
  case record(FactoryTarget?)
  /// `iris://debug/shot`; `MacShots` keeps its own check.
  case shot(URL)

  init?(url: URL) {
    if let record = FactoryRecordLink(url: url) {
      self = .record(record.target)
    } else if let link = ConversationLink(url: url) {
      self = .conversation(link)
    } else if url.scheme?.lowercased() == ConversationLink.scheme, url.host() == "debug", url.path() == "/shot" {
      self = .shot(url)
    } else {
      return nil
    }
  }
}

/// The one entry for links, banner clicks and Handoff. Until the menu-bar label is there to open windows (``ready()``), it holds the newest
/// route: a request made earlier would be lost, so a link that starts the app would do nothing. A link may open a conversation
/// and start a voice reply; it never sends.
@MainActor
final class MacRouter {
  private unowned let root: MacCompositionRoot
  /// `MacShots`, installed by the app.
  var openShot: (URL) -> Void = { _ in }
  /// `ui.route` on the device log (tests replace it): where the route came from and what became of it. Never the link.
  var report: (_ source: String, _ result: String) -> Void
  private var waiting: (route: MacRoute, source: String)?
  private var isReady = false
  /// Bumped by every route that moves the app and by a server change, so a voice reply still reading its memo gives way.
  private var generation = 0
  /// The voice reply that is reading its memo (tests await it).
  private(set) var voiceReply: Task<Void, Never>?

  init(root: MacCompositionRoot, report: @escaping (_ source: String, _ result: String) -> Void) {
    self.root = root
    self.report = report
  }

  /// URLs the system handed the app, in order.
  func open(_ urls: [URL]) {
    for url in urls {
      if let route = MacRoute(url: url) {
        open(route, source: "link")
      } else {
        report("link", "unknown_url")
      }
    }
  }

  func open(_ route: MacRoute, source: String) {
    guard isReady else {
      waiting = (route, source)
      return
    }
    follow(route, source: source)
  }

  /// The menu-bar label can open windows now.
  func ready() {
    guard !isReady else { return }
    isReady = true
    guard let held = waiting else { return }
    waiting = nil
    follow(held.route, source: held.source)
  }

  /// The saved connection went from one server to another: what was asked for belongs to the old one.
  func serverReplaced() {
    waiting = nil
    generation += 1
  }

  private func follow(_ route: MacRoute, source: String) {
    if case .shot(let url) = route {
      openShot(url)
      return
    }
    generation += 1
    guard !root.needsOnboarding else {
      report(source, "not_configured")
      root.showOnboarding(source: source)
      return
    }
    switch route {
    case .otherServer:
      root.showOtherServerNotice(source: source)
      report(source, "other_server")
    case .record(let target):
      root.recording.record(for: target)
      report(source, "record")
    case .conversation(let link):
      root.show(link.memoID, source: source)
      switch link.focus {
      case .none, .keyboard:
        // `show` asks for the reply field, a request only: the field mounts once the memo is loaded, and not every memo has one, so
        // the record claims no caret.
        report(source, "opened")
      case .voice:
        let current = generation
        voiceReply = Task { await reply(toMemo: link.memoID, source: source, generation: current) }
      }
    case .shot:
      break
    }
  }

  /// Reads the memo for its thread and starts a take in it; without one there is no take.
  private func reply(toMemo id: String, source: String, generation current: Int) async {
    let memo: Memo?
    do {
      memo = try await root.fetchMemo(id: id)
    } catch {
      memo = nil
    }
    // A newer route or another server took over while the memo was read.
    guard current == generation else { return }
    // Without a take the keyboard stays where `show` asked for it: the reply field, or the list for a memo with none.
    guard let memo else { return report(source, "read_failed") }
    guard !memo.isDeleted else { return report(source, "deleted") }
    // Only Hermes is answered: the server refuses a Hermes memo in a transcript's thread (`MacMemoDetailModel.replyThreadID`).
    guard memo.mode == .hermes, let threadID = memo.threadId else {
      return report(source, "no_thread")
    }
    let receiver = await root.linkReceiver(for: memo, in: threadID)
    guard current == generation else { return }
    switch root.recording.phase {
    case .idle, .failed:
      root.recording.start(mode: .hermes, threadID: threadID, receiver: receiver)
      report(source, "voice")
    case .starting, .recording, .stopping:
      report(source, "take_running")
    }
  }
}
