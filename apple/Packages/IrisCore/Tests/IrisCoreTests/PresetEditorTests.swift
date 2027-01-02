import Foundation
import Testing

@testable import IrisCore

@MainActor
@Suite("Preset editor")
struct PresetEditorTests {
  private let standard = ModelPreset(
    id: "standard", label: "Standard", detail: "", isDefault: true, model: "claude-sonnet-5-6", modelName: "Sonnet 5.6",
    effort: "low")
  private let thorough = ModelPreset(
    id: "thorough", label: "Thorough", detail: "", model: "claude-opus-5-6", modelName: "Opus 5.6", effort: "high")

  private func loaded() async -> (FakeAPIClient, PresetStore, PresetEditor) {
    let api = FakeAPIClient()
    await api.setPresets([standard, thorough])
    let store = PresetStore(client: api, cache: InMemoryPresetCache())
    let editor = PresetEditor(store: store)
    await editor.load()
    return (api, store, editor)
  }

  @Test("A saved change is in the chip's catalog at once")
  func savedChangeShowsAtOnce() async {
    let (_, store, editor) = await loaded()
    editor.set(effort: "max", of: editor.rows[0].key)
    await editor.save()
    #expect(editor.failure == nil)
    #expect(!editor.isDirty)
    #expect(store.catalog.shown()?.effort == "max")
    #expect(store.catalog.shown()?.id == "standard")
  }

  @Test(
    "A refused or offline save says so and keeps what was typed",
    arguments: [
      (APIError.transport(.notConnectedToInternet), PresetEditor.Failure.offline),
      (APIError.server(status: 400, body: ErrorBody(error: .badRequest, message: "unknown model")), .refused),
      (APIError.server(status: 503, body: ErrorBody(error: .unavailable, message: "no models")), .unavailable),
    ])
  func failedSaveKeepsEdits(error: APIError, expected: PresetEditor.Failure) async {
    let (api, store, editor) = await loaded()
    editor.set(effort: "max", of: editor.rows[0].key)
    let typed = editor.choices
    await api.enqueueFailure(error, for: .presets)
    await editor.save()
    #expect(editor.failure == expected)
    #expect(editor.choices == typed)
    #expect(editor.isDirty)
    #expect(store.catalog.shown()?.effort == "low")
    // Opening the page again reads the server's list and keeps the edits.
    await editor.load()
    #expect(editor.choices == typed)
  }

  @Test("Rows can be added up to five, reordered, marked default and removed down to one")
  func editing() async {
    let (_, _, editor) = await loaded()
    for _ in 0..<5 { editor.add() }
    #expect(editor.rows.count == PresetEditor.maxRows)
    #expect(Set(editor.rows.map { "\($0.model) \($0.effort)" }).count == PresetEditor.maxRows)
    editor.move(editor.rows[1].key, by: -1)
    #expect(editor.rows[0].presetID == "thorough")
    editor.makeDefault(editor.rows[0].key)
    #expect(editor.choices.first?.isDefault == true)
    editor.remove(editor.rows[0].key)
    #expect(editor.defaultKey == editor.rows[0].key)
    for row in editor.rows { editor.remove(row.key) }
    #expect(editor.rows.count == 1)
  }

  @Test("Reset returns to the configured list and drops the edits")
  func reset() async {
    let (_, store, editor) = await loaded()
    editor.remove(editor.rows[1].key)
    await editor.save()
    #expect(store.catalog.items.count == 1)
    await editor.reset()
    #expect(editor.rows.map(\.presetID) == ["standard", "thorough"])
    #expect(store.catalog.items.count == 2)
  }

  @Test("A server without presets, one that cannot read its models and an unreachable one are told apart")
  func states() async {
    let api = FakeAPIClient()
    let editor = PresetEditor(store: PresetStore(client: api, cache: InMemoryPresetCache()))
    await api.enqueueFailure(APIError.transport(.cannotConnectToHost), for: .presets)
    await editor.load()
    #expect(editor.status == .offline)
    await editor.load()
    #expect(editor.status == .unsupported)
    await api.setPresets([standard])
    await api.setPresetModels(nil)
    await editor.load()
    #expect(editor.status == .ready)
    #expect(editor.modelsUnavailable)
    #expect(!editor.canEdit)
  }
}
