import AVFAudio
import Foundation

/// The two sounds of a call, which say what the silent line cannot.
enum CallTone: String, CaseIterable, Sendable {
  /// Hermes has taken a request.
  case taken
  /// It still works on one, said quieter and again every few seconds.
  case working
}

/// When a call sounds a tone. Only while a request is open, never over speech: it hears who speaks from the call's own levels.
struct CallToneSchedule {
  /// The quiet before "taken": the server takes a request in a pause too, and he may go on.
  static let takenQuiet: TimeInterval = 2
  /// The quiet before the first "working".
  static let workingQuiet: TimeInterval = 5
  static let workingInterval: TimeInterval = 4
  /// Between two confirming tones, so two requests are heard as two.
  static let takenGap: TimeInterval = 1

  private var tasks = 0
  /// Requests taken and not yet confirmed.
  private var unconfirmed = 0
  private var spokeAt: Date?
  private var soundedAt: Date?

  /// The server's count of open requests. True when the tone has to stop: nothing is open any more.
  mutating func setTasks(_ count: Int) -> Bool {
    unconfirmed = min(unconfirmed + max(count - tasks, 0), count)
    tasks = count
    if count == 0 { soundedAt = nil }
    return count == 0
  }

  /// Either side spoke at `now`; the quiet starts over.
  mutating func heard(at now: Date) {
    spokeAt = now
    soundedAt = nil
  }

  /// The tone that is due at `now` while nobody speaks.
  mutating func due(at now: Date) -> CallTone? {
    guard tasks > 0, let spokeAt else { return nil }
    let quiet = now.timeIntervalSince(spokeAt)
    let tone: CallTone
    if unconfirmed > 0 {
      guard quiet >= Self.takenQuiet else { return nil }
      if let soundedAt, now.timeIntervalSince(soundedAt) < Self.takenGap { return nil }
      unconfirmed -= 1
      tone = .taken
    } else {
      guard quiet >= Self.workingQuiet else { return nil }
      if let soundedAt, now.timeIntervalSince(soundedAt) < Self.workingInterval { return nil }
      tone = .working
    }
    soundedAt = now
    return tone
  }
}

/// Plays the tones on the audio session of the moment, so a call hears them on its own route. Synthesized: no sound file.
@MainActor
final class CallTonePlayer {
  private var players: [CallTone: AVAudioPlayer] = [:]

  init() {
    for tone in CallTone.allCases {
      players[tone] = try? AVAudioPlayer(data: Self.wave(of: tone))
    }
  }

  /// False when the system did not play it.
  func play(_ tone: CallTone) -> Bool {
    guard let player = players[tone] else { return false }
    player.currentTime = 0
    return player.play()
  }

  func stop() {
    for player in players.values { player.stop() }
  }

  private struct Sine {
    let frequency: Double
    let seconds: Double
    let amplitude: Double
  }

  /// A short sine with a soft rise and fall, as a 16-bit mono WAV file. "Working" is lower, shorter and quieter.
  nonisolated static func wave(of tone: CallTone) -> Data {
    let sine: Sine =
      switch tone {
      case .taken: Sine(frequency: 660, seconds: 0.18, amplitude: 0.2)
      case .working: Sine(frequency: 440, seconds: 0.12, amplitude: 0.07)
      }
    let rate = 44_100
    let count = Int(Double(rate) * sine.seconds)
    var data = Data()
    func append<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: Array("RIFF".utf8))
    append(UInt32(36 + count * 2))
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(rate))
    append(UInt32(rate * 2))
    append(UInt16(2))
    append(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    append(UInt32(count * 2))
    for index in 0..<count {
      let envelope = sin(Double.pi * Double(index) / Double(count))
      let sample = sin(2 * Double.pi * sine.frequency * Double(index) / Double(rate))
      append(Int16(sample * envelope * envelope * sine.amplitude * Double(Int16.max)))
    }
    return data
  }
}
