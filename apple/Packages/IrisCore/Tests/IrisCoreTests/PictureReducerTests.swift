import Foundation
import Testing
import UniformTypeIdentifiers

@testable import IrisCore

@Suite("PictureReducer")
struct PictureReducerTests {
  @Test("a large picture is reduced to 2048 px on the long side and becomes a JPEG")
  func reducesALargePicture() throws {
    let prepared = try #require(PictureReducer.prepare(PictureFixtures.data(width: 4000, height: 3000)))
    #expect(prepared.width == 2048 && prepared.height == 1536)
    let described = try #require(PictureFixtures.describe(prepared.jpeg))
    #expect(described.type == UTType.jpeg.identifier)
    #expect((described.width, described.height) == (2048, 1536))
  }

  @Test("a small picture is not enlarged")
  func keepsASmallPicture() throws {
    let prepared = try #require(PictureReducer.prepare(PictureFixtures.data(width: 300, height: 200)))
    #expect((prepared.width, prepared.height) == (300, 200))
  }

  @Test("the thumbnail is small and decodes")
  func thumbnail() throws {
    let prepared = try #require(PictureReducer.prepare(PictureFixtures.data(width: 1200, height: 600)))
    let thumbnail = try #require(PictureFixtures.describe(prepared.thumbnail))
    #expect(max(thumbnail.width, thumbnail.height) <= PictureReducer.thumbnailPixel)
    #expect(thumbnail.width > thumbnail.height, "the shape is kept")
  }

  @Test("the orientation is applied, so a rotated photo comes out upright")
  func appliesTheOrientation() throws {
    // Orientation 6: the pixels are stored sideways and shown rotated a quarter turn.
    let sideways = PictureFixtures.data(width: 400, height: 200, type: .jpeg, orientation: 6)
    let prepared = try #require(PictureReducer.prepare(sideways))
    #expect((prepared.width, prepared.height) == (200, 400))
  }

  @Test("a transparent picture is flattened into a JPEG")
  func flattensTransparency() throws {
    let prepared = try #require(PictureReducer.prepare(PictureFixtures.data(width: 64, height: 64, transparent: true)))
    #expect(PictureFixtures.describe(prepared.jpeg)?.type == UTType.jpeg.identifier)
  }

  @Test("bytes that are no picture give nothing")
  func refusesText() {
    #expect(PictureReducer.prepare(Data("not a picture".utf8)) == nil)
    #expect(PictureReducer.prepare(Data()) == nil)
  }
}
