import IrisCore
import SwiftUI

/// One model choice on a settings page: the default mark, the model, the effort, and a menu to reorder or remove it. Both apps
/// draw it; each puts it in its own container.
public struct ModelPresetRow: View {
  private let editor: PresetEditor
  private let row: PresetEditor.Row

  public init(editor: PresetEditor, row: PresetEditor.Row) {
    self.editor = editor
    self.row = row
  }

  private var position: Int { editor.rows.firstIndex { $0.key == row.key } ?? 0 }
  private var isDefault: Bool { editor.defaultKey == row.key }

  #if os(macOS)
    private let target = Theme.Spacing.macHitTarget
  #else
    private let target = Theme.Spacing.tapTarget
  #endif

  public var body: some View {
    HStack(spacing: Theme.Spacing.xs) {
      Button {
        editor.makeDefault(row.key)
      } label: {
        Image(systemName: isDefault ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isDefault ? Theme.Accent.tint : Theme.Ink.faint)
          .frame(minWidth: target, minHeight: target)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(!editor.canEdit)
      .accessibilityLabel(Text("Default", bundle: #bundle, comment: "The model choice used unless another is picked"))
      .accessibilityAddTraits(isDefault ? .isSelected : [])
      .accessibilityIdentifier("presets.default.\(position)")

      Picker(selection: Binding(get: { row.model }, set: { editor.set(model: $0, of: row.key) })) {
        // A model the server no longer offers stays listed on its own row, so the picker never shows nothing.
        if !editor.models.contains(where: { $0.id == row.model }) {
          Text(verbatim: editor.name(ofModel: row.model)).tag(row.model)
        }
        ForEach(editor.models) { Text(verbatim: $0.name).tag($0.id) }
      } label: {
        Text("Model", bundle: #bundle, comment: "VoiceOver label of the chip that picks the model of a memo")
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .fixedSize()
      .disabled(!editor.canEdit)
      .accessibilityIdentifier("presets.model.\(position)")

      Picker(selection: Binding(get: { row.effort }, set: { editor.set(effort: $0, of: row.key) })) {
        if !editor.efforts.contains(row.effort) {
          Text(verbatim: ModelPresetNames.effort(row.effort)).tag(row.effort)
        }
        ForEach(editor.efforts, id: \.self) { Text(verbatim: ModelPresetNames.effort($0)).tag($0) }
      } label: {
        Text("Effort", bundle: #bundle, comment: "How long a model thinks")
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .fixedSize()
      .disabled(!editor.canEdit)
      .accessibilityIdentifier("presets.effort.\(position)")

      Spacer(minLength: 0)
      actions
    }
  }

  private var actions: some View {
    Menu {
      Button {
        editor.move(row.key, by: -1)
      } label: {
        Label {
          Text("Move up", bundle: #bundle, comment: "Reorders a model choice")
        } icon: {
          Image(systemName: "arrow.up")
        }
      }
      .disabled(position == 0)
      Button {
        editor.move(row.key, by: 1)
      } label: {
        Label {
          Text("Move down", bundle: #bundle, comment: "Reorders a model choice")
        } icon: {
          Image(systemName: "arrow.down")
        }
      }
      .disabled(position == editor.rows.count - 1)
      Button(role: .destructive) {
        editor.remove(row.key)
      } label: {
        Label {
          Text("Remove", bundle: #bundle, comment: "Removes a model choice")
        } icon: {
          Image(systemName: "trash")
        }
      }
      .disabled(!editor.canRemove)
    } label: {
      Image(systemName: "ellipsis")
        .accessibilityLabel(Text("More", bundle: #bundle, comment: "Menu of a model choice: reorder and remove"))
        .frame(minWidth: target, minHeight: target)
        .contentShape(.rect)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(!editor.canEdit)
    .accessibilityIdentifier("presets.actions.\(position)")
  }
}

/// The sentences of the model settings page, the same on both apps.
public enum ModelPresetPageText {
  public static var note: String {
    String(
      localized: "The checked choice is used unless you pick another one. Both apps share this list.", bundle: #bundle,
      comment: "Model settings: footer of the list")
  }

  /// Why the page shows no list, or why the list cannot be changed; `nil` when neither is the case.
  @MainActor
  public static func state(of editor: PresetEditor) -> String? {
    switch editor.status {
    case .loading: nil
    case .offline:
      String(localized: "The server cannot be reached.", bundle: #bundle, comment: "Model settings: no list")
    case .failed:
      String(localized: "The model list could not be read.", bundle: #bundle, comment: "Model settings: no list")
    case .unsupported:
      String(localized: "This server offers no choice of model.", bundle: #bundle, comment: "Model settings: no list")
    case .ready where editor.modelsUnavailable:
      String(
        localized: "The server cannot read its models right now, so the list cannot be changed.", bundle: #bundle,
        comment: "Model settings: the list is read-only")
    case .ready: nil
    }
  }

  public static func failure(_ failure: PresetEditor.Failure) -> String {
    switch failure {
    case .offline:
      String(
        localized: "Not saved: the server cannot be reached. Your changes are still here.", bundle: #bundle,
        comment: "Model settings: save failed")
    case .refused:
      String(
        localized: "Not saved: the server refused the list. Your changes are still here.", bundle: #bundle,
        comment: "Model settings: save failed")
    case .unavailable:
      String(
        localized: "Not saved: the server cannot check the models right now. Your changes are still here.",
        bundle: #bundle, comment: "Model settings: save failed")
    }
  }
}
