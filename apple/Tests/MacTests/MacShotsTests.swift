import Foundation
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac live shots")
struct MacShotsTests {
  private let shot: URL
  private let defaults: UserDefaults
  private let folders: MacShotFolders

  init() throws {
    shot = try #require(URL(string: "iris://debug/shot"))
    let suite = "mac-shots-\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: suite))
    folders = MacShotFolders(
      root: URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory))
  }

  private func names() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folders.root.path(percentEncoded: false))) ?? []).sorted()
  }

  @Test("the URL is ignored while the default is off, and nothing is written")
  func gateClosed() {
    #expect(!MacShotGate.accepts(shot, defaults: defaults))
    let shots = MacShots(root: MacCompositionRoot(arguments: ["-IrisFakeData"]), defaults: defaults, folders: folders)
    shots.open([shot])
    #expect(shots.running == nil)
    #expect(names().isEmpty)
  }

  @Test("with the default on only iris://debug/shot is accepted")
  func gateOpen() throws {
    defaults.set(true, forKey: MacShotGate.defaultsKey)
    #expect(MacShotGate.accepts(shot, defaults: defaults))
    for other in ["iris://debug/other", "iris://memo/abc", "iris://debug", "https://debug/shot"] {
      #expect(!MacShotGate.accepts(try #require(URL(string: other)), defaults: defaults))
    }
  }

  @Test("the manifest names the version, the build and each picture's window, scope and appearance")
  func manifest() throws {
    let folder = try folders.create()
    var manifest = MacShotManifest(version: "0.1.2", build: "34", sha: "abc", takenAt: Date(timeIntervalSince1970: 0))
    manifest.pictures = [
      .init(file: "main-chats.png", window: "Iris", scope: "chats", appearance: "dark", source: "windowServer")
    ]
    try manifest.write(to: folder)
    let data = try Data(contentsOf: folder.appending(path: MacShotManifest.fileName))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["version"] as? String == "0.1.2")
    #expect(json["build"] as? String == "34")
    let picture = try #require((json["pictures"] as? [[String: String]])?.first)
    #expect(picture["window"] == "Iris")
    #expect(picture["scope"] == "chats")
    #expect(picture["appearance"] == "dark")
  }

  @Test("each run has a folder of its own, and a folder older than a day is deleted")
  func pruning() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = try folders.create(now: now)
    let second = try folders.create(now: now)
    #expect(first.lastPathComponent == "20270115T080000Z")
    #expect(second.lastPathComponent == "20270115T080000Z-2")
    let day = MacShotFolders.maxAge
    for (folder, age) in [(first, day + 60), (second, day - 60)] {
      try FileManager.default.setAttributes(
        [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: folder.path(percentEncoded: false))
    }
    folders.prune(now: now)
    #expect(names() == [second.lastPathComponent])
  }
}
