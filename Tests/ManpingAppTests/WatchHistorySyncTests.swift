import AppKit
import Foundation
import ManpingCore
import XCTest

@testable import ManpingApp

private final class HistoryTestStore: AuthCredentialStore, @unchecked Sendable {
  func load() -> [HTTPCookie] {
    ["SESSDATA": "fixture-history-session", "bili_jct": "fixture-history-csrf"]
      .compactMap {
        HTTPCookie(properties: [.name: $0.key, .value: $0.value, .domain: ".bilibili.com",
          .path: "/"])
      }
  }
  func save(_ cookies: [HTTPCookie]) {}
  func loadToken() -> AppToken? {
    AppToken(mid: 123, accessToken: "fixture-access", refreshToken: "fixture-refresh", expiresAt: 9_999_999_999)
  }
  func saveToken(_ value: AppToken?) {}
  func clear() {}
}

private actor HistoryTestTransport: AuthTransport {
  private(set) var requests: [URLRequest] = []
  private var failures = 0
  init(failures: Int = 0) { self.failures = failures }
  func send(_ request: URLRequest) async throws -> AuthHTTPResponse {
    requests.append(request)
    if failures > 0 {
      failures -= 1
      throw URLError(.notConnectedToInternet)
    }
    return AuthHTTPResponse(body: Data(#"{"code":0,"message":"0","ttl":1,"data":{}}"#.utf8),
      response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor final class WatchHistorySyncTests: XCTestCase {
  private func temporaryURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Manping-\(name)-\(UUID().uuidString).json")
  }

  private func response(_ request: URLRequest, status: Int = 200, body: String) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !condition() {
      guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func waitForRequests(_ count: Int, transport: HistoryTestTransport) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while await transport.requests.count < count {
      guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func testFailedQueryIsReplayedAfterSuccessfulConnectionTest() async throws {
    let cacheURL = temporaryURL("history-cache")
    let outboxURL = temporaryURL("history-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var requests: [URLRequest] = []
    var failQuery = true
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      requests.append(request)
      if request.url!.path.hasSuffix("/query") {
        if failQuery {
          failQuery = false
          return self.response(request, status: 500, body: "{}")
        }
        return self.response(request, body: #"{"status":"success","data":{"BV1fixture":{"bvid":"BV1fixture","watched":true,"progress":42,"duration":100,"finished":false,"view_at":1234}}}"#)
      }
      return self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    store.request("BV1fixture")
    try await wait { requests.filter { $0.url!.path.hasSuffix("/query") }.count == 1 }
    XCTAssertEqual(store.record("BV1fixture"), nil)

    let result = await store.testConnection()
    XCTAssertEqual(result, "连接成功。")
    XCTAssertEqual(requests.filter { $0.url!.path.hasSuffix("/query") }.count, 2)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 42)
  }

  func testFailedReportPersistsAndReplaysAfterSuccessfulConnectionTest() async throws {
    let cacheURL = temporaryURL("history-cache")
    let outboxURL = temporaryURL("history-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var requests: [URLRequest] = []
    var failReport = true
    let isReport = { (request: URLRequest) in
      request.url!.path.hasSuffix("/report") || request.url!.path.hasSuffix("/report-batch")
    }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      requests.append(request)
      if isReport(request) {
        if failReport {
          failReport = false
          return self.response(request, status: 500, body: "{}")
        }
        return self.response(request, body: #"{"status":"success"}"#)
      }
      return self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    let item = WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BV1fixture", title: "Fixture")
    store.report(item, seconds: 42)
    try await wait { requests.count == 1 }
    try await wait { store.serverStatus != nil }
    let persisted = try String(contentsOf: outboxURL, encoding: .utf8)
    XCTAssertTrue(persisted.contains("BV1fixture"))
    XCTAssertTrue(store.serverStatus != nil)

    _ = await store.testConnection()
    try await wait { requests.filter(isReport).count == 2 }
    try await wait { (try? String(contentsOf: outboxURL, encoding: .utf8)) == "{}" }
    XCTAssertNil(store.serverStatus)
  }

  func testOfficialHistoryRetriesTheSamePositionAfterAFailure() async throws {
    let transport = HistoryTestTransport(failures: 1)
    let service = BiliService(transport: transport, credentials: HistoryTestStore(), now: { Date(timeIntervalSince1970: 1000) })
    try await service.restoreCookies()
    let snapshot = await service.authSnapshot()
    var reports = 0
    let reporter = WatchProgressReporter(service: service, enabled: { true }, onReport: { _, _, _ in reports += 1 })
    let player = PlayerModel()
    defer { player.shutdown() }
    player.time = 42
    let item = WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BV1fixture")

    reporter.begin(item, player: player, identity: snapshot)
    reporter.flush()
    try await waitForRequests(1, transport: transport)
    try await Task.sleep(for: .milliseconds(20))
    reporter.begin(item, player: player, identity: snapshot)
    reporter.flush()
    try await waitForRequests(2, transport: transport)
    XCTAssertEqual(reports, 2)
  }

  func testSavedProgressSurvivesANewStoreAndResumesTheNextOpen() async throws {
    let cacheURL = temporaryURL("resume-history-cache")
    let outboxURL = temporaryURL("resume-history-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    let transport: @MainActor @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
      (Data(#"{"status":"success"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
        httpVersion: nil, headerFields: nil)!)
    }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: transport)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    let item = WatchProgressReporter.Item(aid: 10, cid: 20, bvid: "BV1fixture", duration: 100)
    store.report(item, seconds: 42)
    store.flushLocal()
    XCTAssertTrue((try? String(contentsOf: cacheURL, encoding: .utf8))?.contains("BV1fixture") == true)

    let restored = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: transport)
    restored.configure(enabled: true, baseURL: "https://fixture.invalid")
    XCTAssertEqual(restored.record(item.bvid)?.progress, 42)

    _ = NSApplication.shared
    let service = BiliService(transport: HistoryTestTransport(), credentials: HistoryTestStore())
    let app = AppModel(probeService: service, observeIdentity: false)
    app.debugSuppressPlaybackWindows = true
    app.debugSetDefaultOpenMode(.mainWindow)
    app.debugSetWatchHistory(restored)
    defer { app.shutdown() }
    let video = Video(bvid: item.bvid, title: "Resume fixture", cid: item.cid, aid: item.aid)
    app.open(video, mode: .mainWindow)
    await app.debugVideoLoadRequest?.value
    XCTAssertEqual(app.debugRequestedStart, 42)
    restored.report(item, seconds: 73, sessionID: UUID())
    app.open(video, mode: .mainWindow)
    await app.debugVideoLoadRequest?.value
    XCTAssertEqual(app.debugRequestedStart, 73)
  }

  func testExplicitStartLinkOverridesTheSavedHistoryPosition() async throws {
    _ = NSApplication.shared
    let service = BiliService(transport: HistoryTestTransport(), credentials: HistoryTestStore())
    let app = AppModel(probeService: service, observeIdentity: false)
    app.debugSuppressPlaybackWindows = true
    app.debugSetDefaultOpenMode(.mainWindow)
    defer { app.shutdown() }
    let store = WatchHistoryStore(cacheURL: nil, outboxURL: nil)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    let item = WatchProgressReporter.Item(aid: 10, cid: 20, bvid: "BV1fixture", duration: 100)
    store.report(item, seconds: 42)
    app.debugSetWatchHistory(store)
    let video = Video(bvid: item.bvid, title: "Resume fixture", cid: item.cid, aid: item.aid)
    app.open(video, startAt: 7, part: 1, mode: .mainWindow)
    await app.debugVideoLoadRequest?.value
    XCTAssertEqual(app.debugRequestedStart, 7)
  }

  func testLocalProgressIsSavedWhileServerSyncIsDisabled() async throws {
    let cacheURL = temporaryURL("local-history-cache")
    defer { try? FileManager.default.removeItem(at: cacheURL) }
    var requests = 0
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: nil, transport: { request in
      requests += 1
      return self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: false, baseURL: "")
    store.report(WatchProgressReporter.Item(aid: 10, cid: 20, bvid: "BV1fixture", duration: 100), seconds: 42)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 42)
    try await wait { (try? String(contentsOf: cacheURL, encoding: .utf8))?.contains("BV1fixture") == true }
    let restored = WatchHistoryStore(cacheURL: cacheURL, outboxURL: nil)
    restored.configure(enabled: false, baseURL: "")
    XCTAssertEqual(restored.record("BV1fixture")?.progress, 42)
    XCTAssertEqual(requests, 0)
  }

  func testRewatchStartsANewSessionAndRejectsTheOldSession() {
    let store = WatchHistoryStore(cacheURL: nil, outboxURL: nil)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    let item = WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BV1fixture", duration: 100)
    let oldSession = UUID(), newSession = UUID()
    store.report(item, seconds: 90, sessionID: oldSession)
    store.report(item, seconds: 5, sessionID: newSession)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 5)
    XCTAssertEqual(store.record("BV1fixture")?.finished, false)
    store.report(item, seconds: 90, sessionID: oldSession)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 5)
  }

  /// 心跳与关闭时的 flush 必须在同一会话内持续推进本地记录（续播依赖它）；被新会话取代的
  /// 旧会话仍不能把进度拖回去。
  func testSuccessiveHeartbeatsOfOneSessionAdvanceTheRecord() {
    let store = WatchHistoryStore(cacheURL: nil, outboxURL: nil)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    let item = WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BV1fixture", duration: 600)
    let session = UUID()
    store.report(item, seconds: 30, sessionID: session)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 30)
    store.report(item, seconds: 95, sessionID: session)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 95,
      "同一会话的后续心跳必须推进记录，而不是把进度冻结在第一次上报")
    store.report(item, seconds: 120, sessionID: session)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 120, "关闭播放时的 flush 也要落进记录")
    let replaced = UUID()
    store.report(item, seconds: 200, sessionID: replaced)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 200)
    store.report(item, seconds: 30, sessionID: session)
    XCTAssertEqual(store.record("BV1fixture")?.progress, 200, "被取代的旧会话不能拖回进度")
  }

  func testLateOfficialHistoryCannotOverwriteANewViewingSession() async throws {
    let cacheURL = temporaryURL("history-cache")
    let outboxURL = temporaryURL("history-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var continuation: CheckedContinuation<[String: WatchRecord], Never>?
    let store = WatchHistoryStore(fetchOfficial: {
      await withCheckedContinuation { continuation = $0 }
    }, cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    store.refreshOfficial()
    store.report(WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BV1fixture", duration: 100),
      seconds: 5, sessionID: UUID())
    continuation?.resume(returning: ["BV1fixture": WatchRecord(bvid: "BV1fixture", watched: true,
      progress: 90, duration: 100, finished: true, viewAt: 1)])
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(store.record("BV1fixture")?.progress, 5)
  }

  /// 聚合同步必须一次拿到早期完播视频并落盘：旧的 356 页分页方式既高频又会漏掉
  /// 最旧的那部分。新接口一条记录只带四个字段，客户端不再自己遍历归档。
  func testArchiveSyncFillsEarlyFinishedVideos() async throws {
    let cacheURL = temporaryURL("archive-sync-cache")
    let outboxURL = temporaryURL("archive-sync-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var requests: [URLRequest] = []
    let transport: @MainActor @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
      requests.append(request)
      let body = #"{"status":"success","data":{"records":[{"bvid":"BVearly","watched":true,"progress":100,"duration":100,"finished":true,"view_at":100},{"bvid":"BVnewer","watched":true,"progress":100,"duration":100,"finished":true,"view_at":300}],"next":0,"has_more":false,"server_at":300}}"#
      return self.response(request, body: body)
    }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: transport)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    store.syncArchiveIfNeeded()
    try await wait { store.record("BVnewer") != nil }
    XCTAssertEqual(store.record("BVearly")?.finished, true)
    XCTAssertEqual(store.record("BVnewer")?.viewAt, 300)
    XCTAssertEqual(requests.count, 1, "聚合同步必须只发一个请求，而不是逐页遍历归档")
    XCTAssertTrue(requests.first?.url?.absoluteString.contains("/sync") == true)
    try await Task.sleep(for: .milliseconds(1000))
    let saved = try XCTUnwrap(try? String(contentsOf: cacheURL, encoding: .utf8))
    XCTAssertTrue(saved.contains("BVearly"), "早期完播状态必须落盘，重进页面后才能保持标记")
  }

  /// 增量同步把上次的 server_at 作为 since 发回服务端，只取变更记录。
  func testArchiveSyncUsesIncrementalSince() async throws {
    let cacheURL = temporaryURL("archive-since-cache")
    let outboxURL = temporaryURL("archive-since-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var requests: [URLRequest] = []
    let transport: @MainActor @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
      requests.append(request)
      let body = #"{"status":"success","data":{"records":[{"bvid":"BVinc","watched":true,"progress":42,"duration":100,"finished":false,"view_at":500}],"server_at":500}}"#
      return self.response(request, body: body)
    }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: transport)
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    store.syncArchiveIfNeeded()
    try await wait { store.record("BVinc") != nil }
    store.refreshArchiveSync()
    try await wait { requests.count >= 2 }
    let second = try XCTUnwrap(requests.last?.httpBody)
    let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: second) as? [String: Any])
    XCTAssertEqual(payload["since"] as? Int64, 500, "第二次同步必须带上上次 server_at")
  }

  /// 服务端还没有 /sync 时，客户端必须回退到归档分页，早期已读不能因此丢失。
  func testArchiveSyncFallsBackToPagingOnOldServer() async throws {
    let cacheURL = temporaryURL("archive-fallback-cache")
    let outboxURL = temporaryURL("archive-fallback-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      self.response(request, status: 404, body: "{}")
    })
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    var pages = 0
    let service = ClientHistoryService(baseURL: "https://fixture.invalid", token: "", transport: { request in
      pages += 1
      let body = pages == 1
        ? #"{"status":"success","data":{"records":[{"bvid":"BVold","title":"Old","cover":"","author":"","author_mid":0,"duration":100,"progress":100,"view_at":100,"finished":true}],"next":200,"supports_filtering":true}}"#
        : #"{"status":"success","data":{"records":[],"next":0,"supports_filtering":true}}"#
      return self.response(request, body: body)
    })
    store.syncArchiveIfNeeded(service)
    try await wait { store.record("BVold") != nil }
    XCTAssertEqual(store.record("BVold")?.finished, true)
    XCTAssertEqual(pages, 2, "旧服务端必须回退分页并读到 next=0")
  }

  /// 服务端还没有 /report-batch 时，outbox 仍要逐条上报，不能卡住心跳。
  func testReportBatchFallsBackToSingleReport() async throws {
    let cacheURL = temporaryURL("batch-fallback-cache")
    let outboxURL = temporaryURL("batch-fallback-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    var paths: [String] = []
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      let path = request.url!.path
      paths.append(path)
      if path.hasSuffix("/report-batch") { return self.response(request, status: 404, body: "{}") }
      return self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: true, baseURL: "https://fixture.invalid")
    store.report(WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BVfallback", title: "F"), seconds: 30)
    try await wait { (try? String(contentsOf: outboxURL, encoding: .utf8)) == "{}" }
    XCTAssertTrue(paths.contains { $0.hasSuffix("/report") && !$0.hasSuffix("/report-batch") },
      "批量接口 404 后必须回退单条上报")
    XCTAssertNil(store.serverStatus)
  }

  /// 延迟写盘排程时捕获的快照不能回写内存：查询/心跳在 800ms 窗口内产生的新状态必须保留。
  func testDelayedDiskWriteDoesNotRevertNewerMemoryState() async throws {
    let cacheURL = temporaryURL("persist-race-cache")
    let outboxURL = temporaryURL("persist-race-outbox")
    defer { try? FileManager.default.removeItem(at: cacheURL); try? FileManager.default.removeItem(at: outboxURL) }
    let store = WatchHistoryStore(cacheURL: cacheURL, outboxURL: outboxURL, transport: { request in
      self.response(request, body: #"{"status":"success"}"#)
    })
    store.configure(enabled: false, baseURL: "")
    let item = WatchProgressReporter.Item(aid: 1, cid: 2, bvid: "BVrace", duration: 100)
    let session = UUID()
    store.report(item, seconds: 10, sessionID: session)
    store.report(item, seconds: 90, sessionID: session)
    XCTAssertEqual(store.record("BVrace")?.progress, 90)
    try await Task.sleep(for: .milliseconds(1200))
    XCTAssertEqual(store.record("BVrace")?.progress, 90,
      "延迟写盘完成后，旧快照不能覆盖查询/心跳刚写入的状态")
    let saved = try XCTUnwrap(try? Data(contentsOf: cacheURL))
    let decoded = try JSONDecoder().decode([String: WatchRecord].self, from: saved)
    XCTAssertEqual(decoded["BVrace"]?.progress, 90, "磁盘上也不能留下旧快照")
  }
}
