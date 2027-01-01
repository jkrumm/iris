import AVFoundation
import Testing

/// Recordings written for a test: a quiet tone at 8 kHz, as WAV or AAC by the file's extension.
enum AudioFixtures {
  static func write(_ url: URL, seconds: Int) throws {
    let rate = 8_000
    let isWave = url.pathExtension == "wav"
    var settings: [String: Any] = [AVSampleRateKey: Double(rate), AVNumberOfChannelsKey: 1]
    if isWave {
      settings[AVFormatIDKey] = kAudioFormatLinearPCM
      settings[AVLinearPCMBitDepthKey] = 16
    } else {
      settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
    }
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
    buffer.frameLength = buffer.frameCapacity
    let samples = try #require(buffer.floatChannelData?[0])
    for index in 0..<rate { samples[index] = 0.1 * sin(Float(index) * 0.35) }
    for _ in 0..<seconds { try file.write(from: buffer) }
    file.close()
  }
}
