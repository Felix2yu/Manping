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
