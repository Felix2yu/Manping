import ManpingCore
import XCTest
@testable import ManpingApp

@MainActor final class SettingsLayoutTests: XCTestCase {
  func testSidebarSelectionRequestsGroupAnchorAndClearsSearch() {
    let selection = SettingsSelection()
    selection.query = "代理"
    selection.select(group: .network)
    XCTAssertEqual(selection.active, .group(.network))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.group(.network))
    XCTAssertEqual(selection.query, "")
    let revision = selection.navigationRevision
    XCTAssertTrue(selection.isNavigating)

    // 程序化滚动结束前，滚动监听回报的高亮不会把高亮改到途经的分组。
    selection.reveal(.group(.danmaku))
    XCTAssertEqual(selection.active, .group(.network))
    selection.finishNavigation(revision)
    XCTAssertFalse(selection.isNavigating)
    XCTAssertNil(selection.scrollTarget)
    selection.reveal(.group(.danmaku))
    XCTAssertEqual(selection.active, .group(.danmaku))
  }

  func testSearchHitScrollsToItsCardAndPagesMapToInlineBlocks() {
    let selection = SettingsSelection()
    selection.query = "代理"
    selection.navigate(.card(.network, "代理"))
    XCTAssertEqual(selection.active, .group(.network))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.card(.network, "代理"))
    XCTAssertEqual(selection.query, "")

    selection.navigate(.page(.acknowledgements))
    XCTAssertEqual(selection.active, .acknowledgements)
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.acknowledgements)

    selection.navigate(.page(.playerBar))
    XCTAssertEqual(selection.active, .group(.controls))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.card(.controls, "播放控制条"))

    selection.navigate(.page(.recommendationFilters))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.card(.general, "推荐过滤"))
    selection.navigate(.page(.sync))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.card(.general, "iCloud 同步"))
    selection.navigate(.page(.settingsBackup))
    XCTAssertEqual(selection.scrollTarget, SettingsAnchor.card(.advanced, "备份与恢复"))
  }

  func testEveryNavigableCardAndGroupHasItsOwnAnchor() {
    var anchors = Set<String>()
    anchors.insert(SettingsAnchor.acknowledgements)
    for group in MacSettingGroup.allCases {
      XCTAssertTrue(anchors.insert(SettingsAnchor.group(group)).inserted)
      for title in MacSettingsNavigation.sectionTitles(for: group) {
        XCTAssertTrue(anchors.insert(SettingsAnchor.card(group, title)).inserted)
      }
    }
    // 页面目标都落在连续页里实际存在的分组或卡片上。
    for page in [SettingsPage.playerBar, .recommendationFilters, .sync, .settingsBackup] {
      XCTAssertTrue(anchors.contains(SettingsAnchor.pageAnchor(page)))
    }
    XCTAssertEqual(SettingsAnchor.pageAnchor(.playerBar), SettingsAnchor.card(.controls, "播放控制条"))
    XCTAssertEqual(SettingsAnchor.pageAnchor(.recommendationFilters), SettingsAnchor.card(.general, "推荐过滤"))
    XCTAssertEqual(SettingsAnchor.pageAnchor(.sync), SettingsAnchor.card(.general, "iCloud 同步"))
    XCTAssertEqual(SettingsAnchor.pageAnchor(.settingsBackup), SettingsAnchor.card(.advanced, "备份与恢复"))
  }

  func testRepeatedNavigationStillBumpsRevisionAndInterruptReleasesSpy() {
    let selection = SettingsSelection()
    selection.select(group: .general)
    let first = selection.navigationRevision
    selection.select(group: .general)
    XCTAssertEqual(selection.navigationRevision, first + 1)

    selection.interruptNavigation()
    XCTAssertFalse(selection.isNavigating)
    selection.reveal(.group(.network))
    XCTAssertEqual(selection.active, .group(.network))
  }
}
