import Foundation
import Speech

/// Where Apple's speech model of one language stands on this device. The system keeps the model and shares it between apps.
nonisolated enum SpeechModelState: Sendable, Equatable {
  /// The device or the language has no on-device recognizer.
  case unsupported
  /// Supported, and the model is not on the device.
  case missing
  /// The system is fetching it; the fraction (0 to 1) is nil when this run of the app did not start the download.
  case downloading(Double?)
  case installed
  /// The last download failed, with the system's reason.
  case failed(String)
}

/// The system's speech model as a port: what the live preview asks before it recognizes, and the one way to download it.
/// Production: `SystemSpeechModelStatus`. Fake: `FakeSpeechModelStatus`.
nonisolated protocol SpeechModelStatus: Sendable {
  /// Reads the truth from the system. Never starts a download. Never `.failed`: a failure is what `download` throws.
  func state(for locale: Locale) async -> SpeechModelState

  /// Downloads and installs the model of `locale` (hundreds of MB). Only ever called for a press of the user.
  func download(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
}

/// `SpeechTranscriber` and `AssetInventory` (iOS and macOS 26).
nonisolated struct SystemSpeechModelStatus: SpeechModelStatus {
  struct Unsupported: LocalizedError {
    var errorDescription: String? {
      String(localized: "This language has no speech model.", comment: "Why a speech model download failed")
    }
  }

  func state(for locale: Locale) async -> SpeechModelState {
    guard SpeechTranscriber.isAvailable else { return .unsupported }
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return .unsupported }
    // `installedLocales` is the gate of the preview, not `AssetInventory.status`.
    let installed = await SpeechTranscriber.installedLocales
    if installed.contains(where: { $0.identifier(.bcp47) == supported.identifier(.bcp47) }) { return .installed }
    let status = await AssetInventory.status(forModules: [Self.transcriber(supported)])
    return status == .downloading ? .downloading(nil) : .missing
  }

  func download(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Unsupported() }
    // Nil: nothing is left to install.
    guard
      let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber(supported)])
    else { return }
    let observation = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { value, _ in
      progress(value.fractionCompleted)
    }
    defer { observation.invalidate() }
    try await request.downloadAndInstall()
  }

  /// The module the preview recognizes with: the asset request is per module.
  static func transcriber(_ locale: Locale) -> SpeechTranscriber {
    SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
      attributeOptions: [])
  }
}
