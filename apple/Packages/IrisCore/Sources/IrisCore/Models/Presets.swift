import Foundation

/// One model preset the owner can pick for a memo's turn (`GET /v1/presets`): a label and a detail to show, with the model and
/// effort behind it; never the provider.
public struct ModelPreset: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var label: String
  public var detail: String
  /// The preset a memo runs on when none is asked for; exactly one preset of a list has it.
  public var isDefault: Bool
  /// The model's id, its name to show and the reasoning effort; `nil` when the preset names none or the server is older.
  public var model: String?
  public var modelName: String?
  public var effort: String?

  public init(
    id: String, label: String, detail: String, isDefault: Bool = false, model: String? = nil,
    modelName: String? = nil, effort: String? = nil
  ) {
    self.id = id
    self.label = label
    self.detail = detail
    self.isDefault = isDefault
    self.model = model
    self.modelName = modelName
    self.effort = effort
  }

  private enum CodingKeys: String, CodingKey {
    case id, label, detail, model, modelName, effort
    case isDefault = "default"
  }
}

/// A model a preset can be given.
public struct PresetModel: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// `GET /v1/presets`: the presets in the server's order, empty when it has none.
public struct PresetList: Codable, Hashable, Sendable {
  public var items: [ModelPreset]
  /// What can be chosen for a replaced list. `modelsUnavailable` stands in for `models` when the server cannot read them.
  public var models: [PresetModel]?
  public var modelsUnavailable: Bool?
  public var efforts: [String]?

  public init(
    items: [ModelPreset], models: [PresetModel]? = nil, modelsUnavailable: Bool? = nil, efforts: [String]? = nil
  ) {
    self.items = items
    self.models = models
    self.modelsUnavailable = modelsUnavailable
    self.efforts = efforts
  }
}

/// One entry of a replaced list (`PUT /v1/presets`): no `id` makes a new entry.
public struct PresetChoice: Codable, Hashable, Sendable {
  public var id: String?
  public var model: String
  public var effort: String
  public var isDefault: Bool?

  public init(id: String? = nil, model: String, effort: String, isDefault: Bool = false) {
    self.id = id
    self.model = model
    self.effort = effort
    self.isDefault = isDefault ? true : nil
  }

  private enum CodingKeys: String, CodingKey {
    case id, model, effort
    case isDefault = "default"
  }
}

/// The body of `PUT /v1/presets`.
public struct ReplacePresetsRequest: Codable, Hashable, Sendable {
  public var items: [PresetChoice]

  public init(items: [PresetChoice]) {
    self.items = items
  }
}

/// A line of the preset menu: the preset and whether it is the one in use.
public struct PresetOption: Hashable, Sendable, Identifiable {
  public var preset: ModelPreset
  public var isSelected: Bool

  public var id: String { preset.id }

  public init(preset: ModelPreset, isSelected: Bool) {
    self.preset = preset
    self.isSelected = isSelected
  }
}

/// The presets the server offers and how a pick maps onto them. A pick is the preset's id, or `nil` for none made yet: a new memo
/// then runs on the default and a conversation keeps its own. An empty catalog (a server without presets) offers no pick at all.
public struct PresetCatalog: Hashable, Sendable {
  public var items: [ModelPreset]

  public init(items: [ModelPreset] = []) {
    self.items = items
  }

  /// A server without presets: no chip, and no `preset` is ever sent.
  public var isEmpty: Bool { items.isEmpty }

  /// The preset a memo runs on when none is asked for.
  public var defaultPreset: ModelPreset? { items.first(where: \.isDefault) ?? items.first }

  public func preset(id: String) -> ModelPreset? { items.first { $0.id == id } }

  /// The preset to show: the pick, else the conversation's own (`conversation`, the preset of its latest turn), else the default.
  /// An id the server no longer has (removed since it was picked or cached) shows as the next one in line, never as itself.
  public func shown(chosen: String? = nil, conversation: String? = nil) -> ModelPreset? {
    if let chosen, let preset = preset(id: chosen) { return preset }
    if chosen == nil, let conversation, let preset = preset(id: conversation) { return preset }
    return defaultPreset
  }

  /// Whether the preset sits after the default in the server's order: the stronger ones, which the chip tints.
  public func isAboveDefault(_ preset: ModelPreset) -> Bool {
    guard let defaultPreset, let at = items.firstIndex(of: preset), let base = items.firstIndex(of: defaultPreset)
    else {
      return false
    }
    return at > base
  }

  /// The menu: every preset in the server's order, the one `shown(chosen:conversation:)` names checked.
  public func options(chosen: String? = nil, conversation: String? = nil) -> [PresetOption] {
    let current = shown(chosen: chosen, conversation: conversation)
    return items.map { PresetOption(preset: $0, isSelected: $0 == current) }
  }

  /// What goes into the request: the pick, or `nil` to leave it to the server (a new memo runs on the default, a conversation
  /// keeps its preset). Nothing is sent for a server without presets, and a pick the server no longer has is dropped, so the
  /// memo runs on the default instead of naming a preset that is gone.
  public func wireID(for chosen: String?) -> String? {
    guard let chosen, preset(id: chosen) != nil else { return nil }
    return chosen
  }
}
