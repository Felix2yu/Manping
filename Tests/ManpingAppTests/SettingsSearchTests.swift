import XCTest
@testable import ManpingApp

final class SettingsSearchTests: XCTestCase {
  func testSearchFindsCatalogAndStandaloneEntries() {
    let proxy = SettingsSearch.results(for: "代理")
    XCTAssertTrue(proxy.contains { $0.title == "代理" && $0.context == "网络 › 代理" })
    let nodes = SettingsSearch.results(for: "节点")
    XCTAssertTrue(nodes.contains { $0.title == "不使用 P2P 节点" && $0.context == "网络 › 节点优选" })

    let backup = SettingsSearch.results(for: "备份")
    XCTAssertTrue(backup.contains { $0.title == "备份与恢复" && $0.context == "高级 › 备份与恢复" })

    let ai = SettingsSearch.results(for: "AI 服务")
    XCTAssertTrue(ai.contains { $0.title == "AI 服务" })
  }

  func testMergedRowsAreSearchableOnce() {
    let open = SettingsSearch.results(for: "打开视频时")
    XCTAssertTrue(open.contains { $0.title == "打开视频时" && $0.context == "通用 › 行为" })
    XCTAssertFalse(open.contains { $0.title == "在主窗口中播放" || $0.title == "播放显示模式" })

    let playlist = SettingsSearch.results(for: "列表播完")
    XCTAssertTrue(playlist.contains { $0.title == "列表播完后" && $0.context == "播放 › 连续播放" })
    XCTAssertFalse(playlist.contains { $0.title == "列表播完后停止" || $0.title == "列表播完后播放相关推荐" })
  }

  func testSearchIsEmptyForUnrelatedQueryAndIgnoresHiddenKeys() {
    XCTAssertTrue(SettingsSearch.results(for: "完全不存在的设置项").isEmpty)
    XCTAssertFalse(SettingsSearch.results(for: "BBDown").contains { $0.title == "使用 BBDown 下载" })
  }
}
