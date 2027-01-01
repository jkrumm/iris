import Foundation
import Observation

/// The speech model behind the live words, as Settings shows it: read when the tab opens, downloaded only on a press. It belongs
/// to the composition root, so closing Settings does not stop a download; after a restart the system says where it stands.
@MainActor
@Observable
final class MacSpeechModel {
  /// Nil until the system was asked.
  private(set) var state: SpeechModelState?
  /// The language the live words listen for (`LivePreviewSource.locale`).
  let locale: Locale
  let status: any SpeechModelStatus
  private var download: Task<Void, Never>?

  init(status: any SpeechModelStatus, locale: Locale = .current) {
    self.status = status
    self.locale = locale
  }

  var languageName: String {
    let code = locale.language.languageCode?.identifier ?? locale.identifier
    return locale.localizedString(forLanguageCode: code) ?? code
  }

  /// The title of the download button, nil when there is nothing to press.
  var buttonTitle: String? {
    switch state {
    case .missing:
      String(localized: "Download \(languageName)", comment: "Settings: fetches the speech model of a language")
    case .failed: String(localized: "Retry", comment: "Settings: tries the speech model download again")
    case .unsupported, .downloading, .installed, nil: nil
    }
  }

  /// The word beside the row when nothing is to be pressed.
  var readyText: String? {
    state == .installed ? String(localized: "Ready", comment: "Settings: the speech model is installed") : nil
  }

  /// The line under the row.
  var note: String? {
    switch state {
    case .missing, .downloading:
      String(localized: "Apple's speech model. It stays on this Mac.", comment: "Settings: what the download is")
    case .failed(let reason): reason
    case .unsupported:
      String(
        localized: "This Mac has no speech model for \(languageName), so no words appear while a recording runs.",
        comment: "Settings: the live words cannot work here")
    case .installed, nil: nil
    }
  }

  /// A download that this run did not start is going on: only the system knows when it ends.
  var isFollowing: Bool { download == nil && state == .downloading(nil) }

  func refresh() async {
    guard download == nil else { return }
    let read = await status.state(for: locale)
    guard download == nil else { return }
    // The reason of a failed download stays while the model is still missing.
    if case .failed = state, read == .missing { return }
    state = read
  }

  /// One download at a time: a second press while it runs does nothing.
  func startDownload() {
    guard download == nil else { return }
    switch state {
    case .missing, .failed: break
    case .unsupported, .downloading, .installed, nil: return
    }
    state = .downloading(0)
    // Owned by `download`, which lives as long as the app: nothing cancels it.
    download = Task {
      do {
        try await status.download(for: locale) { fraction in
          Task { @MainActor in self.advance(to: fraction) }
        }
        let read = await status.state(for: locale)
        download = nil
        state = read
      } catch {
        download = nil
        state = .failed(error.localizedDescription)
      }
    }
  }

  /// Waits for the download in flight (tests and pictures).
  func settled() async { await download?.value }

  private func advance(to fraction: Double) {
    guard download != nil, case .downloading(let shown) = state else { return }
    state = .downloading(max(shown ?? 0, min(fraction, 1)))
  }
}
