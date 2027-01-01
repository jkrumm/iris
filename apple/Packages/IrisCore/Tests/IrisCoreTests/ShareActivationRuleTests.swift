import Foundation
import Testing

/// The share extension's activation rule, as xcodegen writes it from `apple/project.yml`, evaluated the way the system does.
@Suite("Share activation rule")
struct ShareActivationRuleTests {
  private static func rule() throws -> NSPredicate {
    var apple = URL(filePath: #filePath)
    for _ in 0..<5 { apple.deleteLastPathComponent() }
    let data = try Data(contentsOf: apple.appending(path: "IrisShare/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let attributes = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
    return NSPredicate(format: try #require(attributes?["NSExtensionActivationRule"] as? String))
  }

  private func offers(_ attachments: [[String]]) throws -> Bool {
    let item = ["attachments": attachments.map { ["registeredTypeIdentifiers": $0] }]
    return try Self.rule().evaluate(with: ["extensionItems": [item]])
  }

  private let picture = ["public.png", "public.file-url"]
  private let link = ["public.url"]
  private let text = ["public.plain-text"]
  private let pdf = ["com.adobe.pdf", "public.file-url"]
  private let textFile = ["public.plain-text", "public.file-url"]
  private let zip = ["public.zip-archive", "public.file-url"]

  @Test("text, a PDF, a link, pictures and a text file offer Iris")
  func offered() throws {
    #expect(try offers([text]))
    #expect(try offers([pdf]))
    #expect(try offers([textFile]))
    #expect(try offers([link]))
    #expect(try offers(Array(repeating: picture, count: 6)))
    #expect(try offers([link, text]))
  }

  @Test("one recording offers Iris, two or one with something else do not")
  func recording() throws {
    let voice = ["com.apple.m4a-audio", "public.file-url"]
    #expect(try offers([voice]))
    #expect(try offers([["com.microsoft.waveform-audio"]]))
    #expect(try !offers([voice, voice]))
    #expect(try !offers([voice, text]))
  }

  @Test("a zip file, a file of another kind, too many of one kind and a mix with either do not")
  func notOffered() throws {
    #expect(try !offers([zip]))
    #expect(try !offers([["public.movie", "public.file-url"]]))
    #expect(try !offers([picture, zip]))
    #expect(try !offers(Array(repeating: picture, count: 7)))
    #expect(try !offers([pdf, pdf]))
    #expect(try !offers([link, link]))
    #expect(try !offers([]))
  }
}
