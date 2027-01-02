import IrisCore
import SwiftUI

/// The words that name a model choice: the model and the effort, such as "Sonnet 5.6 · Low".
public enum ModelPresetNames {
  public static func effort(_ id: String) -> String {
    switch id {
    case "low": String(localized: "Low", bundle: #bundle, comment: "Reasoning effort of a model")
    case "medium": String(localized: "Medium", bundle: #bundle, comment: "Reasoning effort of a model")
    case "high": String(localized: "High", bundle: #bundle, comment: "Reasoning effort of a model")
    case "xhigh": String(localized: "Very high", bundle: #bundle, comment: "Reasoning effort of a model")
    case "max": String(localized: "Maximum", bundle: #bundle, comment: "Reasoning effort of a model")
    default: id
    }
  }
}

extension ModelPreset {
  /// The choice by what it is; the server's label only for a preset that names no model.
  public var title: String {
    guard let name = modelName ?? model else { return label }
    guard let effort else { return name }
    return "\(name) · \(ModelPresetNames.effort(effort))"
  }
}

extension PresetCatalog {
  /// The words for the preset a memo ran on; `nil` for none, and for one that has left the list (its id says nothing).
  public func title(of id: String?) -> String? {
    id.flatMap { preset(id: $0) }?.title
  }
}
