import XCTest
@testable import ManpingCore

final class BiliVideoIDTests: XCTestCase {
  func testOldAndNewAidRangesEncodeToKnownBVIDs() {
    XCTAssertEqual(BiliVideoID.bvid(fromAid: 2), "BV1xx411c7mD")
    XCTAssertEqual(BiliVideoID.bvid(fromAid: 170_001), "BV17x411w7KC")
    // 2020 年后的随机 aid 超出旧算法范围，现行 51 位编码仍与线上 BV 号一致。
    XCTAssertEqual(BiliVideoID.bvid(fromAid: 111_298_867_365_120), "BV1L9Uoa9EUx")
  }

  func testRecommendCardWithoutBVIDStillHasWatchKey() throws {
    // App 推荐卡片只给 aid（BV 号不在 card 里），已看标记必须按 aid 换算后命中。
    let video = try BiliService.appVideo([
      "card_goto": "av", "param": "170001", "title": "推荐视频",
      "args": ["aid": 170_001, "up_name": "UP"],
    ])
    XCTAssertEqual(video.bvid, "")
    XCTAssertEqual(video.id, "av170001")
    XCTAssertEqual(video.watchBVID, "BV17x411w7KC")
  }

  func testExplicitBVIDIsPreservedAndInvalidAidHasNoWatchKey() {
    let video = Video(bvid: "BV1sample001", title: "视频", aid: 170_001)
    XCTAssertEqual(video.watchBVID, "BV1sample001")
    XCTAssertEqual(Video(bvid: "", title: "无标识").watchBVID, "")
  }

  func testVideoIdentityFromDynamicLinks() {
    XCTAssertEqual(BiliVideoID.videoIdentity(from: "https://www.bilibili.com/video/BV17x411w7KC/")?.bvid, "BV17x411w7KC")
    XCTAssertEqual(BiliVideoID.videoIdentity(from: "bilibili://video/170001")?.bvid, "BV17x411w7KC")
    XCTAssertEqual(BiliVideoID.videoIdentity(from: "bilibili://video/170001")?.aid, 170_001)
    XCTAssertEqual(BiliVideoID.videoIdentity(from: "https://www.bilibili.com/video/av170001")?.bvid, "BV17x411w7KC")
    XCTAssertEqual(BiliVideoID.videoIdentity(from: "bilibili://video?aid=170001")?.bvid, "BV17x411w7KC")
    XCTAssertNil(BiliVideoID.videoIdentity(from: "https://www.bilibili.com/read/cv123"))
  }
}
