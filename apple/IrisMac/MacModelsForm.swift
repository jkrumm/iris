import IrisCore
import IrisUI
import SwiftUI

/// The model choices of the chip: up to five, each a model and an effort, one of them the default. Saved on the server, so the
/// iPhone shows the same list.
struct MacModelsForm: View {
  let editor: PresetEditor

  var body: some View {
    Form {
      Section {
        if let state = ModelPresetPageText.state(of: editor) {
          Text(verbatim: state)
            .foregroundStyle(Theme.Ink.muted)
            .accessibilityIdentifier("mac.settings.models.state")
        }
        if editor.status == .loading {
          ProgressView().controlSize(.small)
        }
        ForEach(editor.rows) { ModelPresetRow(editor: editor, row: $0) }
      } footer: {
        if !editor.rows.isEmpty {
          Text(verbatim: ModelPresetPageText.note)
        }
      }
      .macSettingsRow()
      Section {
        HStack {
          if needsRetry {
            Button(String(localized: "Try Again", comment: "Reads the saved connection from the Keychain again")) {
              Task { await editor.load() }
            }
            .accessibilityIdentifier("mac.settings.models.retry")
          }
          if !editor.rows.isEmpty {
            Button(String(localized: "Add", comment: "Adds a model choice")) { editor.add() }
              .disabled(!editor.canAdd)
              .accessibilityIdentifier("mac.settings.models.add")
            Button(String(localized: "Reset", comment: "Back to the server's own list of model choices")) {
              Task { await editor.reset() }
            }
            .disabled(editor.isSaving)
            .accessibilityIdentifier("mac.settings.models.reset")
          }
          Spacer()
          if editor.isDirty {
            Button(String(localized: "Discard", comment: "Drops the unsaved changes of the model choices")) {
              editor.revert()
            }
            .disabled(editor.isSaving)
            .accessibilityIdentifier("mac.settings.models.discard")
          }
          Button(String(localized: "Save", comment: "Saves the settings")) {
            Task { await editor.save() }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(!editor.canSave)
          .accessibilityIdentifier("mac.settings.models.save")
        }
      } footer: {
        if let failure = editor.failure {
          Text(verbatim: ModelPresetPageText.failure(failure))
            .foregroundStyle(Theme.Status.bad)
            .accessibilityIdentifier("mac.settings.models.error")
        }
      }
      .macSettingsRow()
    }
    .macSettingsPane()
    .task(id: editor.serverConnection) { await editor.load() }
  }

  private var needsRetry: Bool {
    editor.status == .offline || editor.status == .failed || editor.modelsUnavailable
  }
}
