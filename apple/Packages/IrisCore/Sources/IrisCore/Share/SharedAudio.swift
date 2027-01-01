@preconcurrency import AVFoundation
import CryptoKit
import Foundation

/// A shared recording (a voice message from another app): a copy of the file in the extension's caches, never its bytes in
/// memory. It goes to the server as AAC parts of five minutes, the segments of a memo.
public struct SharedAudio: Sendable, Equatable {
  /// The file's name.
  public var name: String
  /// The copy.
  public var url: URL
  public var seconds: Double
  /// A digest of the file, read in pieces: the same file shared again is the same recording.
  public var digest: String

  public init(name: String, url: URL, seconds: Double, digest: String) {
    self.name = name
    self.url = url
    self.seconds = seconds
    self.digest = digest
  }

  /// Why a shared recording is not taken.
  public struct Refusal: Error, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
      /// The system cannot read the format, or the file is damaged.
      case unreadable
      /// Longer than `maxSeconds`.
      case tooLong
      /// The copy could not be made, as on a full disk; the file itself may be fine.
      case notCopied
    }

    public var name: String
    public var reason: Reason

    public init(name: String, reason: Reason) {
      self.name = name
      self.reason = reason
    }
  }

  public static let maxSeconds: Double = 60 * 60
  static let partSeconds = 5 * 60
  /// The server's limit on one segment. Five minutes at `bitRate` are about 1.2 MB.
  static let maxPartBytes = 5_000_000
  private static let sampleRate = 16_000
  private static let bitRate = 32_000
  private static let chunk = 1 << 16

  /// Checks the file at `source` and copies it into `directory`.
  static func read(fileAt source: URL, name: String, into directory: URL) -> Result<SharedAudio, Refusal> {
    let unreadable = Refusal(name: name, reason: .unreadable)
    guard let file = try? AVAudioFile(forReading: source), file.length > 0 else { return .failure(unreadable) }
    let seconds = Double(file.length) / file.fileFormat.sampleRate
    guard seconds <= maxSeconds else { return .failure(Refusal(name: name, reason: .tooLong)) }
    let folder = incoming(in: directory).appending(path: UUID().uuidString)
    let copy = folder.appending(path: source.lastPathComponent)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: source, to: copy)
      return .success(SharedAudio(name: name, url: copy, seconds: seconds, digest: try digest(of: copy)))
    } catch {
      try? FileManager.default.removeItem(at: folder)
      return .failure(Refusal(name: name, reason: .notCopied))
    }
  }

  private static func digest(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while try autoreleasepool(invoking: {
      guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
      hasher.update(data: data)
      return true
    }) {}
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  // MARK: Parts

  private static func incoming(in directory: URL) -> URL { directory.appending(path: "incoming") }
  private static func partsRoot(in directory: URL) -> URL { directory.appending(path: "parts") }
  private func folder(in directory: URL) -> URL { Self.partsRoot(in: directory).appending(path: digest) }
  private static func part(_ index: Int, in folder: URL) -> URL { folder.appending(path: "\(index).m4a") }

  /// The parts written for this recording, in order; `nil` when there are none. They are never encoded anew while they are
  /// there: the server refuses other bytes for a segment it has.
  func parts(in directory: URL) -> [URL]? {
    let folder = folder(in: directory)
    var parts: [URL] = []
    while FileManager.default.fileExists(atPath: Self.part(parts.count, in: folder).path) {
      parts.append(Self.part(parts.count, in: folder))
    }
    return parts.isEmpty ? nil : parts
  }

  func removeParts(in directory: URL) {
    try? FileManager.default.removeItem(at: folder(in: directory))
  }

  /// Writes the parts, one after the other. They appear all at once or not at all.
  func encode(in directory: URL) async throws -> [URL] {
    let target = folder(in: directory)
    let scratch = target.appendingPathExtension("tmp")
    let files = FileManager.default
    try? files.removeItem(at: scratch)
    try? files.removeItem(at: target)
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    do {
      try write(into: scratch)
      try files.moveItem(at: scratch, to: target)
    } catch {
      try? files.removeItem(at: scratch)
      throw error
    }
    guard let parts = parts(in: directory) else { throw Refusal(name: name, reason: .unreadable) }
    return parts
  }

  /// Throws a `Refusal` for a source that cannot be decoded; any other error is about writing the parts.
  private func write(into folder: URL) throws {
    let unreadable = Refusal(name: name, reason: .unreadable)
    guard
      let reader = try? AVAudioFile(forReading: url),
      let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.sampleRate), channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: reader.processingFormat, to: format),
      let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.sampleRate)),
      let input = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(Self.chunk))
    else { throw unreadable }
    converter.downmix = reader.processingFormat.channelCount > 1
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(Self.sampleRate), AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: Self.bitRate,
    ]
    let source = ConverterSource(reader: reader, buffer: input)
    var writer: AVAudioFile?
    var index = 0
    var written = 0
    var total = 0
    // A pool per second of audio: an extension has little memory, and an hour is 3600 rounds.
    func step() throws -> Bool {
      var conversionError: NSError?
      // One second of output at a time, so a part ends on its second.
      let status = converter.convert(to: output, error: &conversionError) { _, status in source.next(status) }
      if source.error != nil || conversionError != nil { throw unreadable }
      if output.frameLength > 0 {
        if writer == nil {
          writer = try AVAudioFile(
            forWriting: Self.part(index, in: folder), settings: settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        }
        try writer?.write(from: output)
        written += Int(output.frameLength)
        total += Int(output.frameLength)
        // A header may understate the length.
        guard Double(total) <= (Self.maxSeconds + 1) * Double(Self.sampleRate) else {
          throw Refusal(name: name, reason: .tooLong)
        }
        if written >= Self.partSeconds * Self.sampleRate {
          writer?.close()
          writer = nil
          written = 0
          index += 1
        }
      }
      return !(status == .endOfStream || status == .error || (status == .inputRanDry && output.frameLength == 0))
    }
    while try autoreleasepool(invoking: step) {
      try Task.checkCancellation()
    }
    writer?.close()
  }

  /// Removes the copies and parts of every recording but `keeping`.
  static func purge(_ directory: URL, keeping: SharedAudio? = nil) {
    let files = FileManager.default
    let kept = [keeping?.url.deletingLastPathComponent().lastPathComponent, keeping?.digest].compactMap { $0 }
    for root in [incoming(in: directory), partsRoot(in: directory)] {
      for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where !kept.contains(name) {
        try? files.removeItem(at: root.appending(path: name))
      }
    }
  }
}

/// Feeds the converter from the file. The converter calls its block on the caller's thread, before `convert` returns.
private final class ConverterSource: @unchecked Sendable {
  // @unchecked: used by one `write` at a time, on its thread.
  private let reader: AVAudioFile
  private let buffer: AVAudioPCMBuffer
  private(set) var error: (any Error)?

  init(reader: AVAudioFile, buffer: AVAudioPCMBuffer) {
    self.reader = reader
    self.buffer = buffer
  }

  func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
    guard error == nil, reader.framePosition < reader.length else {
      status.pointee = .endOfStream
      return nil
    }
    do {
      try reader.read(into: buffer)
    } catch {
      self.error = error
      status.pointee = .endOfStream
      return nil
    }
    status.pointee = buffer.frameLength > 0 ? .haveData : .endOfStream
    return buffer.frameLength > 0 ? buffer : nil
  }
}
