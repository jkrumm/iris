import IrisCore
import IrisUI
import SwiftUI

/// The model choices on the Settings tab: the same list as the Mac's Models page.
struct ModelSettingsSection: View {
  let editor: PresetEditor

  var body: some View {
    SettingsGroup(title: String(localized: "Models", comment: "Settings tab and section")) {
      if let state = ModelPresetPageText.state(of: editor) {
        Text(verbatim: state)
          .themeFont(.subheadline)
          .foregroundStyle(Theme.Ink.muted)
          .settingsRow()
          .accessibilityIdentifier("settings.models.state")
      }
      if editor.status == .loading {
        ProgressView().settingsRow()
      }
      ForEach(editor.rows) { ModelPresetRow(editor: editor, row: $0).settingsRow() }
      if needsRetry {
        button(String(localized: "Try Again", comment: "Reads the saved connection from the Keychain again"), "retry") {
          Task { await editor.load() }
        }
      }
      if !editor.rows.isEmpty {
        button(String(localized: "Add", comment: "Adds a model choice"), "add") { editor.add() }
          .disabled(!editor.canAdd)
        button(String(localized: "Reset", comment: "Back to the server's own list of model choices"), "reset") {
          Task { await editor.reset() }
        }
        .disabled(editor.isSaving)
      }
      if editor.isDirty {
        button(String(localized: "Discard", comment: "Drops the unsaved changes of the model choices"), "discard") {
          editor.revert()
        }
        .disabled(editor.isSaving)
        button(String(localized: "Save", comment: "Saves the settings"), "save") {
          Task { await editor.save() }
        }
        .disabled(!editor.canSave)
      }
    } footer: {
      if let failure = editor.failure {
        Text(verbatim: ModelPresetPageText.failure(failure))
          .foregroundStyle(Theme.Status.bad)
          .accessibilityIdentifier("settings.models.error")
      } else if !editor.rows.isEmpty {
        Text(verbatim: ModelPresetPageText.note)
      }
    }
    .task(id: editor.serverConnection) { await editor.load() }
  }

  private var needsRetry: Bool {
    editor.status == .offline || editor.status == .failed || editor.modelsUnavailable
  }

  private func button(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(verbatim: title)
        .themeFont(.subheadline, weight: .semibold)
        .frame(maxWidth: .infinity, minHeight: Theme.Spacing.tapTarget, alignment: .leading)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .settingsRow()
    .accessibilityIdentifier("settings.models.\(id)")
  }
}
