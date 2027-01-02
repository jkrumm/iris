import Foundation
import Observation

/// The list of model choices as the settings page edits it: rows of a model and an effort, one of them the default. It is a
/// copy until `save`, so a refused or offline save keeps what was typed.
@MainActor
@Observable
public final class PresetEditor {
  /// One choice. `key` is the row's identity on screen; `presetID` is the server's, `nil` for a new row.
  public struct Row: Identifiable, Hashable, Sendable {
    public let key: Int
    public var presetID: String?
    public var model: String
    public var effort: String

    public var id: Int { key }
  }

  public enum Status: Hashable, Sendable {
    case loading
    case ready
    /// The server cannot be reached and no list was read.
    case offline
    /// The server was reached and did not answer with a list.
    case failed
    /// A server without presets: there is nothing to choose.
    case unsupported
  }

  /// Why the last save or reset did nothing.
  public enum Failure: Hashable, Sendable {
    case offline
    case refused
    /// The server cannot check a model right now (its model list cannot be read).
    case unavailable
  }

  /// The most rows the server takes.
  public static let maxRows = 5

  public private(set) var status = Status.loading
  public private(set) var rows: [Row] = []
  public private(set) var defaultKey = 0
  public private(set) var models: [PresetModel] = []
  public private(set) var efforts: [String] = []
  /// The server names no model to choose from right now; the list is shown as it is.
  public private(set) var modelsUnavailable = false
  public private(set) var failure: Failure?
  public private(set) var isSaving = false

  @ObservationIgnored private let store: PresetStore
  @ObservationIgnored private var saved: [PresetChoice] = []
  @ObservationIgnored private var items: [ModelPreset] = []
  @ObservationIgnored private var nextKey = 0
  @ObservationIgnored private var connection: Int

  public init(store: PresetStore) {
    self.store = store
    connection = store.connection
  }

  /// Changes when the app talks to another server: the page loads again.
  public var serverConnection: Int { store.connection }

  /// What `save` would send.
  public var choices: [PresetChoice] {
    rows.map { PresetChoice(id: $0.presetID, model: $0.model, effort: $0.effort, isDefault: $0.key == defaultKey) }
  }

  public var isDirty: Bool { choices != saved }
  public var canEdit: Bool { !isSaving && !modelsUnavailable }
  public var canAdd: Bool { canEdit && rows.count < Self.maxRows && !models.isEmpty }
  public var canRemove: Bool { canEdit && rows.count > 1 }
  public var canSave: Bool { canEdit && isDirty && rows.allSatisfy { !$0.model.isEmpty && !$0.effort.isEmpty } }

  /// A model's name to show: the server's, else the one its preset came with, else the id.
  public func name(ofModel id: String) -> String {
    models.first { $0.id == id }?.name ?? items.first { $0.model == id }?.modelName ?? id
  }

  /// Reads the server's list. Edits that were not saved stay, unless the connection changed.
  public func load() async {
    let changed = connection != store.connection
    connection = store.connection
    if changed {
      (rows, saved, status, failure) = ([], [], .loading, nil)
    }
    do {
      let list = try await store.list()
      adopt(list, keepingEdits: isDirty)
    } catch is CancellationError {
      return
    } catch {
      guard rows.isEmpty else { return }
      status = Self.isOffline(error) ? .offline : .failed
    }
  }

  public func add() {
    guard canAdd else { return }
    // The first combination no row has yet.
    let used = Set(rows.map { "\($0.model) \($0.effort)" })
    let free = models.flatMap { model in efforts.map { (model: model.id, effort: $0) } }
      .first { !used.contains("\($0.model) \($0.effort)") }
    guard let free else { return }
    rows.append(Row(key: takeKey(), model: free.model, effort: free.effort))
  }

  public func remove(_ key: Int) {
    guard canRemove, let at = index(of: key) else { return }
    rows.remove(at: at)
    if defaultKey == key { defaultKey = rows[0].key }
  }

  /// Moves a row `offset` places; nothing past either end.
  public func move(_ key: Int, by offset: Int) {
    guard canEdit, let at = index(of: key), rows.indices.contains(at + offset) else { return }
    rows.swapAt(at, at + offset)
  }

  public func makeDefault(_ key: Int) {
    guard canEdit, index(of: key) != nil else { return }
    defaultKey = key
  }

  public func set(model: String, of key: Int) {
    guard canEdit, let at = index(of: key) else { return }
    rows[at].model = model
  }

  public func set(effort: String, of key: Int) {
    guard canEdit, let at = index(of: key) else { return }
    rows[at].effort = effort
  }

  /// Drops the edits.
  public func revert() {
    failure = nil
    show(items)
  }

  public func save() async {
    guard canSave else { return }
    await send { try await $0.replace(self.choices) }
  }

  /// Back to the server's configured list; edits go with it.
  public func reset() async {
    guard !isSaving else { return }
    await send { try await $0.reset() }
  }

  private func send(_ request: (PresetStore) async throws -> PresetList) async {
    failure = nil
    isSaving = true
    defer { isSaving = false }
    do {
      adopt(try await request(store), keepingEdits: false)
    } catch is CancellationError {
      return
    } catch APIError.server(let status, _) where status == 503 {
      failure = .unavailable
    } catch {
      failure = Self.isOffline(error) ? .offline : .refused
    }
  }

  private func adopt(_ list: PresetList, keepingEdits: Bool) {
    models = list.models ?? []
    efforts = list.efforts ?? []
    modelsUnavailable = list.modelsUnavailable == true
    items = list.items
    status = list.items.isEmpty ? .unsupported : .ready
    if keepingEdits {
      saved = Self.choices(of: items)
    } else {
      failure = nil
      show(items)
    }
  }

  private func show(_ items: [ModelPreset]) {
    rows = items.map { Row(key: takeKey(), presetID: $0.id, model: $0.model ?? "", effort: $0.effort ?? "") }
    let marked = items.firstIndex(where: \.isDefault) ?? 0
    defaultKey = rows.indices.contains(marked) ? rows[marked].key : 0
    saved = Self.choices(of: items)
  }

  private static func choices(of items: [ModelPreset]) -> [PresetChoice] {
    let marked = items.firstIndex(where: \.isDefault) ?? 0
    return items.enumerated().map { index, item in
      PresetChoice(id: item.id, model: item.model ?? "", effort: item.effort ?? "", isDefault: index == marked)
    }
  }

  private static func isOffline(_ error: any Error) -> Bool {
    if case APIError.transport = error { true } else { false }
  }

  private func takeKey() -> Int {
    nextKey += 1
    return nextKey
  }

  private func index(of key: Int) -> Int? { rows.firstIndex { $0.key == key } }
}
