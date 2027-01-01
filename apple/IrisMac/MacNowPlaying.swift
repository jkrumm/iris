import MediaPlayer

/// What the system shows for the held clip, and what the media keys act on.
struct MacNowPlayingInfo: Equatable {
  var title: String
  var artist: String
  /// Seconds; zero while the clip's length is not known.
  var duration: Double
  var position: Double
  var isPlaying: Bool
}

/// What the media keys and Control Center may ask of the player.
struct MacNowPlayingCommands {
  let play: @MainActor @Sendable () -> Void
  let pause: @MainActor @Sendable () -> Void
  let toggle: @MainActor @Sendable () -> Void
  let seek: @MainActor @Sendable (Double) -> Void
}

/// The system's "now playing": `begin` takes the media keys for one clip, `report` says where it is, `end` gives the keys back.
@MainActor
protocol MacNowPlaying: AnyObject {
  func begin(_ commands: MacNowPlayingCommands)
  func report(_ info: MacNowPlayingInfo)
  func end()
}

/// `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`. The system may call a handler off the main thread, so each one hops.
@MainActor
final class SystemMacNowPlaying: MacNowPlaying {
  private var targets: [(command: MPRemoteCommand, target: Any)] = []

  func begin(_ commands: MacNowPlayingCommands) {
    end()
    let center = MPRemoteCommandCenter.shared()
    add(center.playCommand) { commands.play() }
    add(center.pauseCommand) { commands.pause() }
    add(center.togglePlayPauseCommand) { commands.toggle() }
    let seek = center.changePlaybackPositionCommand
    let target = seek.addTarget { @Sendable event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      let seconds = event.positionTime
      Task { @MainActor in commands.seek(seconds) }
      return .success
    }
    targets.append((seek, target))
  }

  func report(_ info: MacNowPlayingInfo) {
    var values: [String: Any] = [
      MPMediaItemPropertyTitle: info.title,
      MPMediaItemPropertyArtist: info.artist,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: info.position,
      MPNowPlayingInfoPropertyPlaybackRate: info.isPlaying ? 1.0 : 0.0,
    ]
    if info.duration > 0 { values[MPMediaItemPropertyPlaybackDuration] = info.duration }
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = values
    // macOS has no audio session to read this from.
    center.playbackState = info.isPlaying ? .playing : .paused
  }

  func end() {
    guard !targets.isEmpty else { return }
    for entry in targets { entry.command.removeTarget(entry.target) }
    targets = []
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
    center.playbackState = .stopped
  }

  private func add(_ command: MPRemoteCommand, _ run: @escaping @MainActor @Sendable () -> Void) {
    let target = command.addTarget { @Sendable _ in
      Task { @MainActor in run() }
      return .success
    }
    targets.append((command, target))
  }
}

/// Keeps what a real one would show: fake runs and tests never touch the machine's media keys.
@MainActor
final class FakeMacNowPlaying: MacNowPlaying {
  private(set) var info: MacNowPlayingInfo?
  private(set) var commands: MacNowPlayingCommands?

  func begin(_ commands: MacNowPlayingCommands) { self.commands = commands }
  func report(_ info: MacNowPlayingInfo) { self.info = info }

  func end() {
    info = nil
    commands = nil
  }
}
