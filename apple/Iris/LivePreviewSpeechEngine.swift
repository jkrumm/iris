import AVFAudio
import Foundation
import IrisCapture
import Speech

/// The production preview recognizer: `SpeechTranscriber` driven by a `SpeechAnalyzer` (iOS 26), fed from the recorder's tap.
///
/// Apple's analyzer does not run in the iOS Simulator (`SpeechTranscriber.isAvailable` is false there), so this adapter is
/// compile-checked on the simulator and proven on the phone only (`docs/spikes/device-checklist.md`); the model, the take
/// screen and the failure paths are tested on ``FakeLivePreviewEngine``. Speech recognition needs no permission of its own
/// (`NSSpeechRecognitionUsageDescription` belongs to `SFSpeechRecognizer`); the take already holds the microphone one.
///
/// Never logs, stores or forwards what it hears; a failure is rethrown for the model to record.
nonisolated struct SpeechAnalyzerPreviewEngine: LivePreviewEngine {
  enum Failure: Error {
    case unsupportedLocale
    case noAudioFormat
  }

  /// Where a conversion failure is recorded.
  var log: DeviceLog = DeviceLog.shared

  func isAvailable(for locale: Locale) async -> Bool {
    guard SpeechTranscriber.isAvailable else { return false }
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
    // `installedLocales` is the gate, not `AssetInventory.status`: no download is requested here, ever.
    let installed = await SpeechTranscriber.installedLocales
    return installed.contains { $0.identifier(.bcp47) == supported.identifier(.bcp47) }
  }

  func transcribe(_ audio: AsyncStream<PreviewAudio>, locale: Locale) -> AsyncThrowingStream<PreviewUpdate, any Error> {
    let log = log
    return AsyncThrowingStream { continuation in
      // Owned by the stream: cancelled when its consumer stops, which also stops the analyzer (see `run`).
      let task = Task {
        do {
          try await Self.run(audio, locale: locale, log: log, into: continuation)
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func run(
    _ audio: AsyncStream<PreviewAudio>, locale: Locale, log: DeviceLog,
    into continuation: AsyncThrowingStream<PreviewUpdate, any Error>.Continuation
  ) async throws {
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
      throw Failure.unsupportedLocale
    }
    let transcriber = SpeechTranscriber(
      locale: supported, transcriptionOptions: [],
      reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
      throw Failure.noAudioFormat
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    // Bounded: a recognizer that falls behind drops the oldest audio instead of growing without limit.
    let (input, builder) = AsyncStream<AnalyzerInput>.makeStream(
      bufferingPolicy: .bufferingNewest(128))
    do {
      try await analyzer.start(inputSequence: input)
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          for try await result in transcriber.results {
            continuation.yield(PreviewUpdate(text: String(result.text.characters), isFinal: result.isFinal))
          }
        }
        group.addTask {
          let converter = LivePreviewConverter(target: format, log: log)
          for await chunk in audio {
            if let buffer = converter.convert(chunk) { builder.yield(AnalyzerInput(buffer: buffer)) }
          }
          builder.finish()
          if Task.isCancelled {
            await analyzer.cancelAndFinishNow()
          } else {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
          }
        }
        // The first failure ends the group and cancels the other side; `waitForAll` would wait for it first.
        for try await _ in group {}
      }
    } catch {
      builder.finish()
      await analyzer.cancelAndFinishNow()
      // Rethrown unlogged: `LivePreviewModel` records the one `preview.stopped` event.
      throw error
    }
  }
}
