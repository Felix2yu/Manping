import Foundation
import ManpingCore
import XCTest

@testable import ManpingApp

@MainActor final class VideoPresentationTests: XCTestCase {
  func testThemePaletteNormalizesAccentAndBumpsRevision() {
    let palette = ThemePalette()
    let originalRevision = palette.revision
    palette.apply(hex: "#8a4fff")
    XCTAssertEqual(palette.hex, "8A4FFF")
    XCTAssertEqual(palette.revision, originalRevision + 1)
    palette.apply(hex: "8A4FFF")
    XCTAssertEqual(palette.revision, originalRevision + 1)
  }

  func testWebLinkPrefersBVOverAID() {
    let video = Video(bvid: "BV1sample001", title: "视频", aid: 123)
    XCTAssertEqual(CardActions.webURL(video)?.absoluteString, "https://www.bilibili.com/video/BV1sample001")
  }

  func testWebLinkFallsBackToAIDOnlyWithoutBV() {
    let video = Video(bvid: "", title: "视频", aid: 123)
    XCTAssertEqual(CardActions.webURL(video)?.absoluteString, "https://www.bilibili.com/video/av123")
    XCTAssertNil(CardActions.webURL(Video(bvid: "", title: "视频")))
  }

  func testCollectionCardSaysTheAddedTimeWithoutASecondDate() {
    let longAgo = Int64(Date().timeIntervalSince1970 - 200 * 86_400)
    let text = VideoCard.addedText(longAgo)
    XCTAssertTrue(text.hasSuffix("加入"), text)
    XCTAssertFalse(text.contains("-"), "加入时间不该再给一个绝对日期：\(text)")
  }

  func testVideoCardEqualityFollowsTheVideoNotRebuiltClosures() {
    let video = Video(bvid: "BV1sample001", title: "视频")
    // 每次 body 都会重新创建 action 闭包；相等性只看视频，滚动/分页时才能复用已渲染卡片。
    XCTAssertEqual(VideoCard(video: video, action: {}), VideoCard(video: video, action: {}))
    XCTAssertNotEqual(
      VideoCard(video: video, action: {}),
      VideoCard(video: Video(bvid: "BV1sample002", title: "视频"), action: {}))
    // 右侧日期也是卡片身份的一部分：观看日期变化时不能复用旧卡片。
    XCTAssertNotEqual(
      VideoCard(video: video, action: {}),
      VideoCard(video: video, action: {}, dateText: "2025-10-09"))
    // 会员专享标记参与视频相等性，数据补全后卡片不能复用旧的普通封面状态。
    XCTAssertNotEqual(
      VideoCard(video: video, action: {}),
      VideoCard(video: Video(bvid: "BV1sample001", title: "视频", isMemberOnly: true), action: {}))
  }

  func testDynamicVideoUsesDescriptionWhenTitleIsMissing() throws {
    let item = try dynamic(text: "动态正文", title: "  ")
    XCTAssertEqual(MomentVideoCard.title(for: item), "动态正文")
  }

  func testDynamicVideoKeepsItsOwnTitleAndHasAFinalFallback() throws {
    let titled = try dynamic(text: "动态正文", title: "视频标题")
    let untitled = try dynamic(text: " ", title: "")
    XCTAssertEqual(MomentVideoCard.title(for: titled), "视频标题")
    XCTAssertEqual(MomentVideoCard.title(for: untitled), "视频")
  }

  func testDynamicVideoCoverUsesTheSamePlayCountAsOtherVideoLists() throws {
    let item = try dynamic(text: "", title: "投稿视频", views: 123_456)
    XCTAssertEqual(MomentVideoCard.playText(for: item), "12.3万")
  }

  func testDynamicVideoWithoutViewsHasNoPlayBadge() throws {
    XCTAssertNil(MomentVideoCard.playText(for: try dynamic(text: "", title: "投稿视频", views: 0)))
  }

  private func dynamic(text: String, title: String, views: Int = 10) throws -> RPCDynamic {
    let json = """
    {"id":"dynamic-1","timeLabel":"","text":\(jsonString(text)),"emotes":[],"likes":0,
    "replies":0,"reposts":0,"liked":false,"commentTargetType":1,"commentTargetID":"1",
    "content":{"video":{"_0":{"aid":123,"bvid":"BV1sample001","cid":456,"title":\(jsonString(title)),
    "duration":60,"views":\(views),"uri":""}}}}
    """
    return try JSONDecoder().decode(RPCDynamic.self, from: Data(json.utf8))
  }

  private func jsonString(_ value: String) -> String {
    String(decoding: try! JSONEncoder().encode(value), as: UTF8.self)
  }
}
