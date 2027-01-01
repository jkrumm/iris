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

  private func fixture(_ name: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: "pdf", subdirectory: "Fixtures"))
  }

  private func pdf(_ name: String) throws -> NSItemProvider {
    try #require(NSItemProvider(contentsOf: fixture(name)))
  }

  @Test("text is read, from bytes or a string; a text that is only a web address is a link")
  func text() async throws {
    #expect(await read(provider(.plainText, data: Data("  hello\nworld  ".utf8))) == .text("hello\nworld"))
    #expect(await read(NSItemProvider(object: "marked words" as NSString)) == .text("marked words"))
    let web = try #require(URL(string: "https://example.com/a"))
    #expect(await read(provider(.plainText, data: Data(" https://example.com/a\n".utf8))) == .link(web))
    #expect(await read(provider(.plainText, data: Data("see https://example.com/a".utf8))) != .link(web))
    #expect(await read(provider(.plainText, data: Data([0xC3, 0x28]))) == .unreadable)
    let long = Data(String(repeating: "é", count: ShareItemLoader.maxTextBytes).utf8)
    guard case .text(let head) = await read(provider(.plainText, data: long)) else {
      Issue.record("a long text file is read in part")
      return
    }
    #expect(head.unicodeScalars.count > CreateTextMemoRequest.maxTextCharacters)
  }

  @Test("a small PDF is read page by page, with its name")
  func smallPDF() async throws {
    let read = await read(try pdf("small"))
    let document = SharedDocument(
      name: "small.pdf", pages: ["The first page of a small file", "Its second page"], pageCount: 2)
    #expect(read == .pdf(.success(document)))
  }

  @Test("a scan and a locked PDF give their refusal, and so does a damaged one")
  func refusedPDFs() async throws {
    #expect(await read(try pdf("scan")) == .pdf(.failure(.scan)))
    #expect(await read(try pdf("locked")) == .pdf(.failure(.locked)))
    #expect(await read(provider(.pdf, data: Data("no PDF".utf8))) == .pdf(.failure(.unreadable)))
  }

  @Test("reading stops once the text passes what a memo carries")
  func longPDF() throws {
    let read = SharedDocument.read(pdfAt: try fixture("small"), name: "small.pdf", limit: 10)
    #expect(try read.get().pages.count == 1 && read.get().pageCount == 2)
  }

  @Test("a web link is read; a link of another scheme and a file are not")
  func link() async throws {
    let web = try #require(URL(string: "https://example.com/builder/run/42"))
    #expect(await read(NSItemProvider(object: web as NSURL)) == .link(web))
    let ftp = try #require(URL(string: "ftp://example.com/file"))
    #expect(await read(NSItemProvider(object: ftp as NSURL)) == nil)
    #expect(await read(NSItemProvider(object: URL(fileURLWithPath: "/tmp/a.txt") as NSURL)) == nil)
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
