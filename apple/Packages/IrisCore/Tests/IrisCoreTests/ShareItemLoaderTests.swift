import Foundation
import Testing
import UniformTypeIdentifiers

@testable import IrisCore

@MainActor
@Suite("ShareItemLoader")
struct ShareItemLoaderTests {
  private func provider(_ type: UTType, data: Data) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
      completion(data, nil)
      return nil
    }
    return provider
  }

  private func read(_ provider: NSItemProvider) async -> ShareInput? {
    await ShareItemLoader.read(ProviderBox(provider: provider))
  }

  @Test("a picture's bytes are read as they are, whatever image type they come as")
  func image() async {
    let data = PictureFixtures.data(width: 90, height: 60)
    #expect(await read(provider(.png, data: data)) == .image(data))
    let jpeg = PictureFixtures.data(width: 90, height: 60, type: .jpeg)
    #expect(await read(provider(.jpeg, data: jpeg)) == .image(jpeg))
  }

  @Test("a web link is read; a link of another scheme, a file and plain text are not")
  func link() async throws {
    let web = try #require(URL(string: "https://example.com/builder/run/42"))
    #expect(await read(NSItemProvider(object: web as NSURL)) == .link(web))
    let ftp = try #require(URL(string: "ftp://example.com/file"))
    #expect(await read(NSItemProvider(object: ftp as NSURL)) == nil)
    #expect(await read(NSItemProvider(object: URL(fileURLWithPath: "/tmp/a.txt") as NSURL)) == nil)
    #expect(await read(provider(.plainText, data: Data("hello".utf8))) == nil)
  }

  @Test("the address of a loaded item is a URL, a string or bytes, and only an http or https one counts")
  func webURL() {
    #expect(
      ShareItemLoader.webURL(from: NSString(string: " https://example.com/a ")) == URL(string: "https://example.com/a"))
    #expect(ShareItemLoader.webURL(from: NSURL(string: "http://example.com")!) != nil)
    #expect(ShareItemLoader.webURL(from: NSString(string: "not a link")) == nil)
    #expect(ShareItemLoader.webURL(from: NSString(string: "mailto:a@example.com")) == nil)
  }

  @Test("the model reads pictures and the link from providers, six at most")
  func modelLoad() async throws {
    let model = ShareModel(client: FakeAPIClient())
    let web = try #require(URL(string: "https://example.com/reports"))
    var providers = (100..<108).map { provider(.png, data: PictureFixtures.data(width: $0, height: 60)) }
    providers.append(NSItemProvider(object: web as NSURL))
    await model.load(providers)
    #expect(model.tray.count == 6 && model.link == web && !model.isLoading)
  }
}
