import Foundation
import ManpingCore
import XCTest
@testable import ManpingApp

/// Serves the 冷库 channel (and only that) so the model can be driven without a server.
private actor BacklogHTTP {
  struct Call: @unchecked Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let body: [String: Any]
  }
  private(set) var calls: [Call] = []
  private let unsupported: Bool
  /// Rows returned by page 2 hold a duplicate of page 1 so the model's dedupe is exercised.
  private let restoreEvicts: String?

  init(unsupported: Bool = false, restoreEvicts: String? = nil) {
    self.unsupported = unsupported
    self.restoreEvicts = restoreEvicts
  }

  func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url!
    let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.map { ($0.name, $0.value ?? "") } ?? [])
    let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
    calls.append(Call(method: request.httpMethod ?? "GET", path: url.path, query: query, body: body))
    if unsupported {
      return (Data("404 page not found".utf8),
        HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }
    let payload: String
    switch url.path {
    case "/api/watchlater/backlog":
      let page = Int(query["page"] ?? "1") ?? 1
      if page <= 1 {
        payload = envelope(pageJSON([fixture("BVcold01", state: "cold", title: "冷库里的旧视频", restore: 2),
          fixture("BVhot001", state: "hot", title: "热区里的新视频", progress: 300)], total: 5))
      } else {
        payload = envelope(pageJSON([fixture("BVhot001", state: "hot", title: "热区里的新视频", progress: 300),
          fixture("BVcold02", state: "cold", title: "第二页的视频")], total: 5))
      }
    case "/api/watchlater/backlog/stats":
      payload = envelope(#"{"counts":{"hot":1,"cold":2,"consumed":1},"total":5,"hot_count":1,"capacity":1000,"high_watermark":980,"low_watermark":900,"mode":"auto","disabled":false,"pending_evict":3}"#)
    case "/api/watchlater/backlog/restore":
      let evicted = restoreEvicts.map { "[\"\($0)\"]" } ?? "[]"
      payload = envelope("{\"results\":[{\"bvid\":\"BVcold01\",\"ok\":true,\"state\":\"hot\"}],\"success\":1,\"failed\":0,\"evicted\":\(evicted),\"hot_count\":982}")
    case "/api/watchlater/backlog/evict":
      payload = envelope("{\"results\":[{\"bvid\":\"BVhot001\",\"ok\":true,\"state\":\"cold\"}],\"success\":1,\"failed\":0,\"hot_count\":981}")
    case "/api/watchlater/backlog/consume":
      payload = envelope("{\"results\":[{\"bvid\":\"BVcold01\",\"ok\":true,\"state\":\"consumed\"}],\"success\":1,\"failed\":0}")
    case "/api/watchlater/backlog/pin":
      payload = envelope("{\"bvid\":\"BVcold01\",\"pinned\":true,\"priority\":10}")
    case "/api/watchlater/backlog/meta":
      payload = envelope("{\"bvid\":\"BVcold01\",\"tags\":\"教程, 待复习\",\"note\":\"周末看\"}")
    case "/api/watchlater/backlog/import":
      payload = envelope("{\"results\":[{\"bvid\":\"BVnew0001\",\"ok\":true,\"state\":\"cold\"},{\"bvid\":\"BVnew0002\",\"ok\":true,\"state\":\"hot\"},{\"bvid\":\"BVnew0003\",\"ok\":false,\"reason\":\"获取视频信息失败\"}],\"success\":2,\"failed\":1,\"hot_count\":983}")
    case "/api/watchlater/backlog/sync/wait":
      payload = envelope(#"{"skipped":false,"message":"","mode":"auto","remote_count":1000,"list_len":1000,"total":1000,"complete":true,"added":3,"updated":400,"evicted":12,"consumed":2,"pending_evict":0}"#)
    default:
      return (Data("404 page not found".utf8),
        HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }
    return (Data(payload.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }

  private func envelope(_ data: String) -> String { "{\"status\":\"success\",\"data\":\(data)}" }

  private func pageJSON(_ items: [String], total: Int) -> String {
    "{\"list\":[\(items.joined(separator: ","))],\"total\":\(total),\"page\":1,\"size\":30}"
  }

  private func fixture(_ bvid: String, state: String, title: String, progress: Int = 0,
    restore: Int = 0) -> String
  {
    """
    {"bvid":"\(bvid)","aid":2033000,"title":"\(title)","pic":"","desc":"","duration":600,"tid":188,\
    "tname":"科技","owner_mid":42,"owner_name":"老王","owner_face":"","pubdate":1700000000,\
    "first_add_at":1700000100,"last_add_at":1700000100,"last_seen_at":1700000200,"state":"\(state)",\
    "state_reason":"seen_remote","pinned":false,"priority":0,"tags":"","note":"","progress":\(progress),\
    "progress_at":\(progress > 0 ? 1700000300 : 0),"finished":false,"restore_count":\(restore),\
    "evict_count":0,"evicted_at":0,"restored_at":0,"consumed_at":0,"updated_at":1700000300,\
    "link":"https://www.bilibili.com/video/\(bvid)"}
    """
  }
}

@MainActor final class ViewLaterBacklogModelTests: XCTestCase {
  private func makeService(_ http: BacklogHTTP) -> ClientHistoryService {
    ClientHistoryService(baseURL: "https://archive.fixture", token: "",
      transport: { try await http.send($0) })
  }

  private func makeModel(_ http: BacklogHTTP) -> ViewLaterBacklogModel {
    ViewLaterBacklogModel(service: makeService(http))
  }

  func testRefreshReadsStripAndFirstPage() async throws {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()

    XCTAssertEqual(model.items.map(\.bvid), ["BVcold01", "BVhot001"])
    XCTAssertEqual(model.total, 5)
    XCTAssertTrue(model.hasMore)
    XCTAssertEqual(model.items.first?.state, .cold)
    XCTAssertEqual(model.items.first?.restoreCount, 2)
    XCTAssertEqual(model.items.last?.fraction ?? 0, 0.5, accuracy: 0.001)
    let stats = try XCTUnwrap(model.stats)
    XCTAssertEqual(stats.hotCount, 1)
    XCTAssertEqual(stats.coldCount, 2)
    XCTAssertEqual(stats.consumedCount, 1)
    XCTAssertEqual(stats.capacity, 1000)
    XCTAssertEqual(stats.pendingEvict, 3)
    XCTAssertEqual(stats.modeTitle, "自动腾位")

    let calls = await http.calls
    XCTAssertEqual(calls.map(\.path), ["/api/watchlater/backlog/stats", "/api/watchlater/backlog"])
    let page = try XCTUnwrap(calls.last)
    XCTAssertEqual(page.method, "GET")
    XCTAssertEqual(page.query["page"], "1")
    XCTAssertEqual(page.query["size"], "30")
    XCTAssertEqual(page.query["sort"], "last_add_at")
    XCTAssertEqual(page.query["order"], "desc")
    XCTAssertNil(page.query["state"], "全部 must not send a state parameter")
  }

  func testFiltersAndSearchTravelToTheServer() async throws {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()

    await model.setFilter(.cold)
    await model.search("并发")
    await model.setSort(.oldestFirst)

    let calls = await http.calls
    let last = try XCTUnwrap(calls.last)
    XCTAssertEqual(last.query["state"], "cold")
    XCTAssertEqual(last.query["keyword"], "并发")
    XCTAssertEqual(last.query["sort"], "last_add_at")
    XCTAssertEqual(last.query["order"], "asc")
    XCTAssertEqual(model.appliedKeyword, "并发")
    XCTAssertTrue(model.isEmptyBecauseOfCriteria)

    await model.clearCriteria()
    XCTAssertFalse(model.isEmptyBecauseOfCriteria)
    XCTAssertEqual(model.filter, .all)
  }

  func testLoadNextKeepsOrderAndDropsRepeatedRows() async throws {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()
    await model.loadNext()
    XCTAssertEqual(model.items.map(\.bvid), ["BVcold01", "BVhot001", "BVcold02"],
      "the row page 2 repeats appears once")
    XCTAssertTrue(model.hasMore, "3 of 5 rows: the list is not read to the end yet")

    // Page 3 only repeats rows already read. Paging stops instead of asking forever
    // for a page that cannot make progress (the server's total counts rows the
    // current filters may have excluded).
    await model.loadNext()
    XCTAssertEqual(model.items.count, 3)
    XCTAssertFalse(model.hasMore)
    let calls = await http.calls
    XCTAssertEqual(calls.filter { $0.path == "/api/watchlater/backlog" }.map { $0.query["page"] }, ["1", "2", "3"])
  }

  func testRestoreMovesRowTohotAndAppliesEvictedSlot() async throws {
    let http = BacklogHTTP(restoreEvicts: "BVhot001")
    let model = makeModel(http)
    await model.refresh()

    let cold = try XCTUnwrap(model.items.first { $0.bvid == "BVcold01" })
    await model.restore(cold)

    XCTAssertEqual(model.items.first { $0.bvid == "BVcold01" }?.stateRaw, "hot")
    XCTAssertEqual(model.items.first { $0.bvid == "BVhot001" }?.stateRaw, "cold",
      "the video the server pushed out to free a slot changed state too")
    XCTAssertEqual(model.notice, "已补回。")
    XCTAssertNil(model.actionError)
  }

  func testEvictConsumeAndPinUpdateRows() async throws {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()

    let hot = try XCTUnwrap(model.items.first { $0.bvid == "BVhot001" })
    await model.evict(hot)
    XCTAssertEqual(model.items.first { $0.bvid == "BVhot001" }?.stateRaw, "cold")

    let row = try XCTUnwrap(model.items.first { $0.bvid == "BVcold01" })
    await model.togglePin(row)
    let pinned = try XCTUnwrap(model.items.first { $0.bvid == "BVcold01" })
    XCTAssertTrue(pinned.pinned)
    XCTAssertEqual(pinned.priority, 10)
    XCTAssertEqual(model.notice, "已置顶，自动腾位会跳过它。")

    let calls = await http.calls
    let pinCall = try XCTUnwrap(calls.first { $0.path == "/api/watchlater/backlog/pin" })
    XCTAssertEqual(pinCall.body["pinned"] as? Bool, true)
    XCTAssertEqual(pinCall.body["priority"] as? Int, 10)

    await model.consume(pinned)
    XCTAssertEqual(model.items.first { $0.bvid == "BVcold01" }?.stateRaw, "consumed")
  }

  func testMetaSavesInsideTheSheet() async throws {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()
    let row = model.items[0]
    model.beginEditing(row)
    XCTAssertEqual(model.sheet?.id, "meta-BVcold01")

    let failure = await model.saveMeta(row, tags: " 教程, 待复习 ", note: " 周末看 ")
    XCTAssertNil(failure)
    XCTAssertNil(model.sheet)
    XCTAssertEqual(model.items[0].tags, "教程, 待复习")
    XCTAssertEqual(model.items[0].note, "周末看")
    XCTAssertEqual(model.notice, "已保存标签与备注。")

    let calls = await http.calls
    let call = try? XCTUnwrap(calls.first { $0.path == "/api/watchlater/backlog/meta" })
    XCTAssertEqual(call?.body["tags"] as? String, "教程, 待复习")
  }

  func testSyncRunsTheSameEndpointAsTheScheduledTask() async {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()
    await model.syncNow()
    XCTAssertEqual(model.notice, "远端 1000 条 · 新增 3 · 清理已看完 2 · 腾出 12 条")
    XCTAssertFalse(model.isSyncing)
    let calls = await http.calls
    let call = calls.first { $0.path == "/api/watchlater/backlog/sync/wait" }
    XCTAssertEqual(call?.method, "POST")
  }

  func testImportReportsPerRowOutcome() async {
    let http = BacklogHTTP()
    let model = makeModel(http)
    await model.refresh()
    model.importText = "看这个 https://www.bilibili.com/video/BVnew0001"
    let failure = await model.importLinks()
    XCTAssertNil(failure)
    XCTAssertEqual(model.notice, "已导入 2 个，1 个失败。")
    XCTAssertEqual(model.importText, "", "the box clears once something was imported")
    XCTAssertNil(model.sheet)
  }

  func testOlderServerShowsUpgradeStateInsteadOfAnError() async {
    let http = BacklogHTTP(unsupported: true)
    let model = makeModel(http)
    await model.refresh()
    XCTAssertTrue(model.unsupported)
    XCTAssertNil(model.error)
    XCTAssertTrue(model.items.isEmpty)
  }

  func testSyncSkippedMessageIsShownAsNotice() async {
    let http = BacklogHTTP()
    let model = ViewLaterBacklogModel(service: ClientHistoryService(
      baseURL: "https://archive.fixture", token: "",
      transport: { request in
        let payload = request.url!.path.hasSuffix("stats")
          ? "{\"status\":\"success\",\"data\":{\"counts\":{},\"total\":0,\"hot_count\":0,\"capacity\":1000,\"high_watermark\":980,\"low_watermark\":900,\"mode\":\"auto\",\"disabled\":false,\"pending_evict\":0}}"
          : request.url!.path.hasSuffix("sync/wait")
          ? #"{"status":"success","data":{"skipped":true,"message":"未配置 SESSDATA，已跳过本次库存维护"}}"#
          : "{\"status\":\"success\",\"data\":{\"list\":[],\"total\":0,\"page\":1,\"size\":30}}"
        return (Data(payload.utf8), HTTPURLResponse(url: request.url!, statusCode: 200,
          httpVersion: nil, headerFields: nil)!)
      }))
    await model.syncNow()
    XCTAssertEqual(model.notice, "未配置 SESSDATA，已跳过本次库存维护")
  }
}
