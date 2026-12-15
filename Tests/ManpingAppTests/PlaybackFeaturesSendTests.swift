import Foundation
import ManpingCore
import XCTest

@testable import ManpingApp

private final class SendTestCredentials: AuthCredentialStore, @unchecked Sendable {
  func load() -> [HTTPCookie] { [] }
  func save(_ cookies: [HTTPCookie]) {}
  func loadToken() -> AppToken? {
    AppToken(mid: 7, accessToken: "send-fixture-access", refreshToken: "send-fixture-refresh", expiresAt: 9_999_999_999)
  }
  func saveToken(_ value: AppToken?) {}
  func clear() {}
}

private struct SendTestTransport: AuthTransport {
  func send(_ request: URLRequest) async throws -> AuthHTTPResponse {
    AuthHTTPResponse(body: Data(#"{"code":0,"message":"0","ttl":1,"data":{}}"#.utf8),
      response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

/// 弹幕发送的反馈去哪了：成功是一次性悬浮提示（自动消失），失败才进控制条的常驻行。
@MainActor final class PlaybackFeaturesSendTests: XCTestCase {
  func testSendSuccessGoesToTheTransientToastInsteadOfTheBarRow() async throws {
    let service = BiliService(transport: SendTestTransport(), credentials: SendTestCredentials())
    try await service.restoreCookies()
    _ = await service.authSnapshot()
    let model = PlaybackFeaturesModel(service: service, fixtures: true)
    model.follow(aid: 10, cid: 20)
    defer { model.shutdown() }
    // 身份异步到达；到达前 send 只会给出「正在读取登录状态」的提示，重试直到真正发出。
    // 元数据加载失败（这里的传输不是 fixture 传输）不拦发送，也不影响本断言。
    model.input = "测试弹幕"
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.sentFeedback == nil && ContinuousClock.now < deadline {
      model.send(seconds: 30, requestLogin: {})
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertNotNil(model.sentFeedback, "发送成功应进入一次性悬浮反馈")
    XCTAssertEqual(model.sentFeedback?.text, "本地样本：已验证发送动作，未向真实账号发送。")
    XCTAssertFalse(model.message == "弹幕已发送", "成功反馈不应占用控制条的常驻消息行")
    XCTAssertTrue(model.input.isEmpty)
  }

  func testSendEchoesTheCommentIntoThePlayingTrack() async throws {
    let service = BiliService(transport: SendTestTransport(), credentials: SendTestCredentials())
    try await service.restoreCookies()
    _ = await service.authSnapshot()
    let model = PlaybackFeaturesModel(service: service, fixtures: true)
    let player = PlayerModel()
    defer { model.shutdown(); player.shutdown() }
    player.time = 30
    player.timeline = DanmakuTimeline(comments: [DanmakuComment(time: 5, text: "旧弹幕")])
    model.follow(aid: 10, cid: 20)
    model.input = "自己发的"
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.sentFeedback == nil && ContinuousClock.now < deadline {
      model.send(seconds: 30, player: player, requestLogin: {})
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertNotNil(model.sentFeedback)
    XCTAssertTrue(model.input.isEmpty)
    XCTAssertTrue(player.timeline.visible(at: 30).contains { $0.comment.text == "自己发的" },
      "发送成功后应在当前播放位置回显自己的弹幕")
  }

  func testLoadedTrackKeepsEchoSentWhileDanmakuWasLoading() {
    let player = PlayerModel()
    defer { player.shutdown() }
    XCTAssertTrue(player.insertLocalDanmaku(DanmakuComment(time: 20, text: "我发的")))
    player.loadDanmakuTrack([DanmakuComment(time: 15, text: "已加载")])
    XCTAssertEqual(Set(player.timeline.visible(at: 20.5).map(\.comment.text)), Set(["我发的", "已加载"]))
    player.resetDanmakuTrack()
    XCTAssertTrue(player.timeline.visible(at: 20.5).isEmpty)
  }

  func testDanmakuRefreshPollsAndMergesNewComments() async throws {
    let player = PlayerModel()
    defer { player.shutdown() }
    let initial = [DanmakuComment(time: 1, text: "旧")]
    player.loadDanmakuTrack(initial, raw: initial)
    let refreshed = initial + [DanmakuComment(time: 2, text: "新")]
    player.startDanmakuRefresh(interval: 0.02) { refreshed }
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < deadline {
      if player.timeline.visible(at: 2.5).contains(where: { $0.comment.text == "新" }) { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(player.timeline.visible(at: 2.5).contains { $0.comment.text == "新" },
      "播放期间应定期重新获取并合并新弹幕")
  }

  func testRefreshedDanmakuDeduplicatesOwnEchoOnceServerListsIt() {
    let player = PlayerModel()
    defer { player.shutdown() }
    let initial = [DanmakuComment(time: 10, text: "旧")]
    player.loadDanmakuTrack(initial, raw: initial)
    XCTAssertTrue(player.insertLocalDanmaku(
      DanmakuComment(time: 29.9, text: "自己发的"), submittedMilliseconds: 30_000))
    let second = initial + [DanmakuComment(time: 29, text: "新评论")]
    player.applyRefreshedDanmaku(second, displayed: DanmakuBatchAggregator.aggregate(second))
    XCTAssertEqual(Set(player.timeline.visible(at: 30).map(\.comment.text)),
      Set(["新评论", "自己发的"]))
    let third = second + [DanmakuComment(time: 30, text: "自己发的", userHash: "self-hash")]
    player.applyRefreshedDanmaku(third, displayed: DanmakuBatchAggregator.aggregate(third))
    let visible = player.timeline.visible(at: 30).map(\.comment.text)
    XCTAssertEqual(visible.filter { $0 == "自己发的" }.count, 1,
      "服务端列表包含自己发的那条后，本地回显应去重")
    XCTAssertTrue(visible.contains("新评论"))
  }

  func testSendFailureKeepsThePersistentBarRow() async throws {
    final class FailingTransport: AuthTransport {
      func send(_ request: URLRequest) async throws -> AuthHTTPResponse {
        throw URLError(.notConnectedToInternet)
      }
    }
    let service = BiliService(transport: FailingTransport(), credentials: SendTestCredentials())
    try await service.restoreCookies()
    _ = try? await service.authSnapshot()
    let model = PlaybackFeaturesModel(service: service, fixtures: false)
    model.follow(aid: 10, cid: 20)
    defer { model.shutdown() }
    model.input = "测试弹幕"
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline {
      model.send(seconds: 30, requestLogin: {})
      if model.message?.hasPrefix("没能发送弹幕") == true { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(model.message?.hasPrefix("没能发送弹幕") == true, "失败要留在控制条的常驻消息行")
    XCTAssertNil(model.sentFeedback)
  }
}
