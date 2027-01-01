import Foundation
import Testing

@testable import IrisCore

private func entry(_ version: String, _ groups: [(String, [String])]) -> ReleaseNotesEntry {
  ReleaseNotesEntry(
    version: version, date: "2026-12-01", groups: groups.map { .init(kind: $0.0, items: $0.1) })
}

// A version the test wrote itself; tests may force-unwrap.
// swiftlint:disable:next force_unwrapping - a literal the test wrote, a wrong one should crash the run
private func version(_ text: String) -> ReleaseVersion { ReleaseVersion(text)! }

/// 0.1.0 .. 0.4.0 with notes, 0.3.0 left out (a maintenance release has no entry).
private let releases = [
  entry("0.4.0", [("Added", ["Four."]), ("Fixed", ["Four fix."])]),
  entry("0.2.0", [("Changed", ["Two."]), ("Added", ["Two add."])]),
  entry("0.1.0", [("Fixed", ["One fix."])]),
]

@MainActor
struct WhatsNewSheetTests {
  @Test("three skipped versions merge into Added, Changed, Fixed with the newest first and a version per item")
  func mergesSkippedVersions() throws {
    let sheet = try #require(WhatsNewSheet.merging(releases, after: version("0.0.9"), upTo: version("0.4.0")))
    #expect(sheet.sections.map(\.kind) == [.added, .changed, .fixed])
    #expect(sheet.sections[0].items.map(\.text) == ["Four.", "Two add."])
    #expect(sheet.sections[0].items.map(\.version) == ["0.4.0", "0.2.0"])
    #expect(sheet.sections[2].items.map(\.text) == ["Four fix.", "One fix."])
    #expect(sheet.versions == ["0.4.0", "0.2.0", "0.1.0"])
  }

  @Test("a version with no notes between the others is skipped without a gap")
  func skipsAVersionWithoutNotes() throws {
    let sheet = try #require(WhatsNewSheet.merging(releases, after: version("0.1.0"), upTo: version("0.4.0")))
    #expect(sheet.versions == ["0.4.0", "0.2.0"])
    #expect(sheet.sections.flatMap(\.items).allSatisfy { $0.version != "0.3.0" })
  }

  @Test("releases newer than the running version are not told")
  func stopsAtTheRunningVersion() throws {
    let sheet = try #require(WhatsNewSheet.merging(releases, after: version("0.0.9"), upTo: version("0.2.0")))
    #expect(sheet.versions == ["0.2.0", "0.1.0"])
  }

  @Test("versions compare number by number")
  func comparesNumerically() throws {
    #expect(version("0.10.0") > version("0.9.0"))
    #expect(version("0.24.12") > version("0.24.9"))
    #expect(ReleaseVersion("?") == nil)
    #expect(ReleaseVersion("") == nil)
  }

  @Test("an unknown kind reads as a change")
  func unknownKind() throws {
    let sheet = try #require(
      WhatsNewSheet.merging(
        [entry("0.2.0", [("Deprecated", ["Old."])])], after: version("0.1.0"),
        upTo: version("0.2.0")))
    #expect(sheet.sections.map(\.kind) == [.changed])
  }
}

@MainActor
struct WhatsNewGateTests {
  private func gate(stored: String?) -> (WhatsNewGate, InMemoryWhatsNewStore) {
    let store = InMemoryWhatsNewStore(lastShownVersion: stored)
    return (WhatsNewGate(store: store, releases: releases), store)
  }

  @Test("an update shows one sheet and remembers the version")
  func update() {
    let (gate, store) = gate(stored: "0.1.0")
    let sheet = gate.launchSheet(current: "0.4.0", isCalm: true)
    #expect(sheet?.versions == ["0.4.0", "0.2.0"])
    #expect(store.lastShownVersion == "0.4.0")
    #expect(gate.launchSheet(current: "0.4.0", isCalm: true) == nil)
  }

  @Test("a fresh install shows nothing and remembers the running version")
  func freshInstall() {
    let (gate, store) = gate(stored: nil)
    #expect(gate.launchSheet(current: "0.4.0", isCalm: true) == nil)
    #expect(store.lastShownVersion == "0.4.0")
  }

  @Test("the same version shows nothing")
  func sameVersion() {
    let (gate, store) = gate(stored: "0.4.0")
    #expect(gate.launchSheet(current: "0.4.0", isCalm: true) == nil)
    #expect(store.lastShownVersion == "0.4.0")
  }

  @Test("a downgrade shows nothing and keeps the highest marker, so the way back up tells only what is new")
  func downgrade() {
    let (gate, store) = gate(stored: "0.4.0")
    #expect(gate.launchSheet(current: "0.2.0", isCalm: true) == nil)
    #expect(store.lastShownVersion == "0.4.0")
    #expect(gate.launchSheet(current: "0.4.0", isCalm: true) == nil)
  }

  @Test("a running take at launch holds the sheet back until a calm launch")
  func notCalm() {
    let (gate, store) = gate(stored: "0.1.0")
    #expect(gate.launchSheet(current: "0.4.0", isCalm: false) == nil)
    #expect(store.lastShownVersion == "0.1.0")
    #expect(gate.launchSheet(current: "0.4.0", isCalm: true)?.versions == ["0.4.0", "0.2.0"])
    #expect(store.lastShownVersion == "0.4.0")
  }

  @Test("an update with nothing to tell moves the marker and shows no sheet, calm or not")
  func nothingToTell() {
    let (gate, store) = gate(stored: "0.4.0")
    #expect(gate.launchSheet(current: "0.4.3", isCalm: false) == nil)
    #expect(store.lastShownVersion == "0.4.3")
  }

  @Test("an unreadable version shows nothing and stores nothing")
  func unreadableVersion() {
    let (gate, store) = gate(stored: "0.1.0")
    #expect(gate.launchSheet(current: "?", isCalm: true) == nil)
    #expect(store.lastShownVersion == "0.1.0")
  }
}

struct ReleaseNotesCatalogTests {
  @Test("the bundled placeholder decodes to an empty history, and the script's shape decodes")
  func decodes() throws {
    #expect(ReleaseNotesCatalog.bundledURL != nil)
    #expect(ReleaseNotesCatalog.bundled().isEmpty)
    let json = """
      [{"version": "0.24.11", "date": "2026-12-15", "title": "Quiet nights",
        "groups": [{"kind": "Added", "items": ["A."]}]},
       {"version": "0.21.3", "date": "2026-11-30", "groups": [{"kind": "Changed", "items": ["B."]}]}]
      """
    let entries = try ReleaseNotesCatalog.decode(Data(json.utf8))
    #expect(entries.map(\.version) == ["0.24.11", "0.21.3"])
    #expect(entries[0].title == "Quiet nights")
    #expect(entries[1].title == nil)
    #expect(entries[0].day != nil)
  }
}
