import AVFoundation
import IrisCore
import IrisUI
import Observation
import os

/// What the Mac plays for a memo: the recording or the spoken reply.
enum MacClip: Equatable {
  case recording
  /// The spoken reply in one of its two forms: switching form while one plays starts the other.
  case reply(SpeechVariant)
}

/// The one player of the main window: the memo's recording or its spoken reply. The iPhone's `MemoPlayer` configures an
/// `AVAudioSession`, which macOS does not have, so the Mac plays through a bare `AVPlayer`: the authenticated download is the
/// shared ``MediaDownloader`` (the player only ever sees the file), and one clip plays at a time; starting another stops the first.
/// The position follows a periodic time observer that lives while a clip is held: the inline reply players of the conversation draw
/// it, pause, resume and seek through it.
@MainActor
@Observable
final class MacAudioPlayer {
  /// The clip that is loading or playing, with the memo it belongs to.
  private(set) var current: (memoID: String, clip: MacClip)?
  private(set) var isPlaying = false
  private(set) var isLoading = false
  /// Where the held clip is and how long it is (the item's own length once known), in seconds; zero while nothing is held.
  private(set) var position: Double = 0
  private(set) var duration: Double = 0
  /// Why the last clip did not play, and the memo it was for; cleared by the next start.
  private(set) var failure: String?
  private(set) var failedMemoID: String?

  private var player: AVPlayer?
  private var timeObserver: Any?
  private var endObserver: (any NSObjectProtocol)?
  private var statusObserver: NSKeyValueObservation?
  /// Bumped by every start and stop; a download that finds it changed belongs to a request that is gone.
  private var generation = 0
  private let downloader: MediaDownloader
  private let nowPlaying: any MacNowPlaying
  /// The headline of the chat a memo belongs to, for the system's "now playing".
  @ObservationIgnored var headline: (_ memoID: String) -> String = { _ in "" }
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "player")

  /// `nowPlaying` defaults to the fake: only the production window's player takes the media keys.
  init(downloader: MediaDownloader = .shared, nowPlaying: any MacNowPlaying = FakeMacNowPlaying()) {
    self.downloader = downloader
    self.nowPlaying = nowPlaying
  }

  func isCurrent(_ memoID: String, _ clip: MacClip) -> Bool {
    current?.memoID == memoID && current?.clip == clip
  }

  /// The memo's spoken reply (either form) is loading or playing.
  func isReplyCurrent(_ memoID: String) -> Bool {
    guard let current, current.memoID == memoID else { return false }
    if case .reply = current.clip { return true }
    return false
  }

  /// The memo's spoken reply as an inline player draws it: nothing of it held is idle.
  func replyPlayback(for memoID: String) -> ReplyPlayback {
    guard let current, current.memoID == memoID, case .reply(let variant) = current.clip else { return .idle }
    return ReplyPlayback(
      isActive: true, isPlaying: isPlaying, isLoading: isLoading, position: position, duration: duration,
      choice: ReplyPlayChoice(variant))
  }

  /// The form of the memo's reply the player holds, if it holds one.
  func replyVariant(of memoID: String) -> SpeechVariant? {
    guard let current, current.memoID == memoID, case .reply(let variant) = current.clip else { return nil }
    return variant
  }

  /// Plays `request` for the memo, or stops it when that clip is the one that plays. `nil`: nothing to play.
  func toggle(_ memoID: String, _ clip: MacClip, request: MediaRequest?) {
    if isCurrent(memoID, clip) {
      stop()
      return
    }
    start(memoID, clip, request: request)
  }

  /// The inline player's button: pauses the clip that plays, resumes the one that is paused, ignores a tap while it loads, and
  /// starts `request` from the top when the memo's clip is not the one held.
  func togglePlayback(_ memoID: String, _ clip: MacClip, request: MediaRequest?) {
    guard isCurrent(memoID, clip) else {
      start(memoID, clip, request: request)
      return
    }
    togglePause()
  }

  private func togglePause() {
    if isPlaying { pause() } else { resume() }
  }

  private func pause() {
    guard !isLoading, isPlaying, let player else { return }
    player.pause()
    isPlaying = false
    report()
  }

  private func resume() {
    guard !isLoading, !isPlaying, let player else { return }
    player.play()
    isPlaying = true
    report()
  }

  private func report() {
    guard let current else { return }
    nowPlaying.report(
      MacNowPlayingInfo(
        title: "Iris",  // l10n:ignore the product name
        artist: headline(current.memoID), duration: duration, position: position, isPlaying: isPlaying))
  }

  private func takeMediaKeys() {
    nowPlaying.begin(
      MacNowPlayingCommands(
        play: { [weak self] in self?.resume() }, pause: { [weak self] in self?.pause() },
        toggle: { [weak self] in self?.togglePause() }, seek: { [weak self] in self?.seek(to: $0) }))
    report()
  }

  /// Moves the held clip to `seconds`; the position follows at once.
  func seek(to seconds: Double) {
    guard let player else { return }
    let upper = duration > 0 ? duration : max(seconds, 0)
    position = min(max(seconds, 0), upper)
    player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    report()
  }

  /// Starts `request` from the top for the memo, replacing whatever was held.
  func start(_ memoID: String, _ clip: MacClip, request: MediaRequest?) {
    stop()
    guard let request else { return }
    generation += 1
    let started = generation
    current = (memoID, clip)
    isLoading = true
    failure = nil
    failedMemoID = nil
    Task {
      do {
        let url = try await downloader.localURL(for: request)
        guard started == generation else { return }
        play(url)
      } catch is CancellationError {
        return
      } catch {
        guard started == generation else { return }
        logger.error("clip not loaded: \(String(describing: error), privacy: .public)")
        fail(memoID)
      }
    }
  }

  func stop() {
    generation += 1
    nowPlaying.end()
    player?.pause()
    if let timeObserver { player?.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player = nil
    position = 0
    duration = 0
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    statusObserver = nil
    current = nil
    isPlaying = false
    isLoading = false
  }

  private func play(_ url: URL) {
    let item = AVPlayerItem(url: url)
    let player = AVPlayer(playerItem: item)
    self.player = player
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
    ) { [weak self] time in
      MainActor.assumeIsolated { self?.observe(time) }
    }
    endObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.stop() }
    }
    // A file AVFoundation cannot play downloads fine and only fails on the item.
    let started = generation
    // KVO answers on any thread: the handler only hops, and the item is read on the main actor.
    statusObserver = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] _, _ in
      Task { @MainActor [weak self] in self?.checkItem(generation: started) }
    }
    isLoading = false
    isPlaying = true
    player.play()
    takeMediaKeys()
  }

  private func checkItem(generation started: Int) {
    guard started == generation, let memoID = current?.memoID, let item = player?.currentItem, item.status == .failed
    else { return }
    logger.error("clip not played: \(String(describing: item.error), privacy: .public)")
    fail(memoID)
  }

  private func fail(_ memoID: String) {
    failure = String(localized: "Could not load the audio", comment: "Detail: playback failed")
    failedMemoID = memoID
    stop()
  }

  /// One tick: the position, and the item's own length once AVFoundation knows it.
  private func observe(_ time: CMTime) {
    guard let item = player?.currentItem else { return }
    let length = item.duration.seconds
    let learned = length.isFinite && length > 0 && length != duration
    if learned { duration = length }
    let seconds = time.seconds
    if seconds.isFinite { position = min(max(seconds, 0), duration > 0 ? duration : .infinity) }
    // The system counts on from the last report by itself; only a new length is news.
    if learned { report() }
  }
}
