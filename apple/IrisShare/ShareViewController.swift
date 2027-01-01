import IrisCore
import IrisUI
import SwiftUI
import UIKit

/// The share extension: the system hands it pictures, a web link, text or a PDF, the sheet (IrisUI's `ShareSheetView`) takes the
/// user's words and sends the memo itself with the connection saved in the Keychain group, so the app never opens. The extension has
/// no App Group: the URL travels in the Keychain too (`KeychainDefaultsStorage`).
final class ShareViewController: UIViewController {
  private var model: ShareModel?
  private var loading: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    let model = Self.makeModel()
    self.model = model
    let sheet = ShareSheetView(
      model: model, onCancel: { [weak self] in self?.cancel() }, onFinished: { [weak self] in self?.finish() })
    let host = UIHostingController(rootView: sheet)
    host.view.backgroundColor = .clear
    host.view.translatesAutoresizingMaskIntoConstraints = false
    addChild(host)
    view.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.topAnchor.constraint(equalTo: view.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    host.didMove(toParent: self)

    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    loading = Task { await model.load(providers) }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    loading?.cancel()
  }

  /// The saved connection (`nil` when there is none or the Keychain cannot be read: the sheet says which), the presets (cached in the extension's own defaults, so the chip appears once the first fetch has answered), and the memo record.
  private static func makeModel() -> ShareModel {
    let saved = SavedConnection.read(KeychainCredentialStore(readsAppGroupDefaults: false))
    let client = saved.credentials.map {
      URLSessionAPIClient(baseURL: $0.serverURL, bearerToken: $0.token)
    }
    let presets = client.map { PresetStore(client: $0, cache: UserDefaultsPresetCache()) }
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return ShareModel(
      client: client, isKeychainUnreadable: saved.isUnreadable, presets: presets,
      store: FilePendingShareStore(fileURL: caches.appending(path: "pending-share.json")),
      language: Locale.current.language.languageCode?.identifier, words: .localized,
      factory: client.map { client in
        { @Sendable () async -> (any FactoryAPI)? in
          let address = await FactoryAddress().resolve { try await client.capabilities() }
          return address.map { URLSessionFactoryClient(baseURL: $0) }
        }
      }, audioDirectory: caches.appending(path: "share-audio"))
  }

  private func cancel() {
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  private func finish() {
    extensionContext?.completeRequest(returningItems: nil)
  }
}
