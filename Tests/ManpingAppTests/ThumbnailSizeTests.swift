import XCTest
@testable import ManpingApp

final class ThumbnailSizeTests: XCTestCase {
  func testDisplaySizeRoundsUpToSharedBuckets() {
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 20, scale: 2), 64)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 22, scale: 2), 64)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 32, scale: 2), 64)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 44, scale: 2), 96)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 150, scale: 2), 320)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 220, scale: 2), 512)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: 0, scale: 2), 960)
    XCTAssertEqual(ThumbnailSize.pixels(longEdge: .nan, scale: 2), 960)
  }

  func testGridPixelsFollowsAdaptiveColumns() {
    // Grid minimum 220 + spacing 20 = 240 per column.
    XCTAssertEqual(ThumbnailSize.gridPixels(width: 240, scale: 2, poster: false), 512)
    XCTAssertEqual(ThumbnailSize.gridPixels(width: 480, scale: 2, poster: false), 512)
    XCTAssertEqual(ThumbnailSize.gridPixels(width: 1000, scale: 2, poster: false), 512)
    XCTAssertEqual(ThumbnailSize.gridPixels(width: 1000, scale: 1, poster: false), 256)
    XCTAssertEqual(ThumbnailSize.gridPixels(width: 0, scale: 2, poster: false), 512)
  }

  func testGridThumbnailRangeMatchesStaggeredDecoder() {
    XCTAssertFalse(ThumbnailSize.isGridThumbnail(320))
    XCTAssertTrue(ThumbnailSize.isGridThumbnail(384))
    XCTAssertTrue(ThumbnailSize.isGridThumbnail(512))
    XCTAssertTrue(ThumbnailSize.isGridThumbnail(640))
    XCTAssertFalse(ThumbnailSize.isGridThumbnail(768))
  }
}
