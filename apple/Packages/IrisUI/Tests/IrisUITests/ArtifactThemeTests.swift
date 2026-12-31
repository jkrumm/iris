import SwiftUI
import Testing

@testable import IrisUI

struct ArtifactThemeTests {
  private static let required = [
    "--iris-bg", "--iris-panel", "--iris-ink", "--iris-ink-2", "--iris-muted", "--iris-accent", "--iris-border",
    "--iris-status-good", "--iris-status-warn", "--iris-status-bad", "--iris-status-neutral",
    "--iris-radius-card", "--iris-space-md", "--iris-text-sm", "--iris-font-body", "--iris-font-mono", "color-scheme",
  ]

  @Test("Every key is present and non-empty", arguments: [ColorScheme.light, .dark])
  func completeSet(scheme: ColorScheme) {
    let variables = ArtifactTheme.variables(for: scheme)
    for key in Self.required {
      #expect(variables[key]?.isEmpty == false, "\(key) missing in \(scheme)")
    }
    #expect(variables.values.allSatisfy { !$0.isEmpty })
  }

  @Test("Light and dark carry the same keys and differ in color")
  func schemesDiffer() {
    let light = ArtifactTheme.variables(for: .light)
    let dark = ArtifactTheme.variables(for: .dark)
    #expect(Set(light.keys) == Set(dark.keys))
    for key in ["--iris-bg", "--iris-ink", "--iris-accent", "--iris-border", "--iris-status-bad", "color-scheme"] {
      #expect(light[key] != dark[key], "\(key) is the same in both schemes")
    }
    #expect(light["--iris-space-md"] == dark["--iris-space-md"])
  }

  @Test("Colors are rgb() or rgba() with in-range components", arguments: [ColorScheme.light, .dark])
  func colorsParse(scheme: ColorScheme) throws {
    let pattern = try Regex(#"^rgba?\((\d{1,3}), (\d{1,3}), (\d{1,3})(?:, (\d(?:\.\d{1,3})?))?\)$"#)
    let variables = ArtifactTheme.variables(for: scheme)
    let colors = variables.filter { $0.key.hasPrefix("--iris-") && $0.value.hasPrefix("rgb") }
    #expect(colors.count >= 15)
    for (key, value) in colors {
      let match = try #require(value.wholeMatch(of: pattern), "\(key): \(value)")
      for index in 1...3 {
        let component = try #require(match.output[index].substring.flatMap { Int($0) })
        #expect((0...255).contains(component), "\(key): \(value)")
      }
    }
  }

  @Test("Known values")
  func knownValues() {
    let light = ArtifactTheme.variables(for: .light)
    #expect(light["--iris-bg"] == "rgb(239, 239, 243)")
    #expect(light["--iris-radius-card"] == "14px")
    #expect(light["color-scheme"] == "light")
    #expect(ArtifactTheme.variables(for: .dark)["color-scheme"] == "dark")
  }

  /// The web checks run on Linux without the package, so they read these values from a committed file; this holds it equal
  /// to what the host emits.
  @Test("web/src/dev/theme.json carries the host's values")
  func webFixture() throws {
    var root = URL(filePath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }
    let data = try Data(contentsOf: root.appending(path: "web/src/dev/theme.json"))
    let fixture = try JSONDecoder().decode([String: [String: String]].self, from: data)
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
      var variables = ArtifactTheme.variables(for: scheme)
      variables["color-scheme"] = nil
      #expect(fixture[name] == variables, "\(name)")
    }
  }

  @Test("The JSON helper round-trips the variables", arguments: [ColorScheme.light, .dark])
  func json(scheme: ColorScheme) throws {
    let data = Data(ArtifactTheme.json(for: scheme).utf8)
    let decoded = try JSONDecoder().decode([String: String].self, from: data)
    #expect(decoded == ArtifactTheme.variables(for: scheme))
  }
}
