#if DEBUG
import ManpingCore
import XCTest

@testable import ManpingApp

@MainActor final class SpacePageMemoryTests: XCTestCase {
  func testEachSpaceRestoresItsLastTabAndNewSpacesFollowMostRecentChoice() {
    let defaults = MemoryPreferences()
    XCTAssertEqual(SpacePageMemory.initial(mid: 1, defaults: defaults), "主页")
    SpacePageMemory.save("投稿", mid: 1, defaults: defaults)
    XCTAssertEqual(SpacePageMemory.read(mid: 1, defaults: defaults), "投稿")
    XCTAssertEqual(SpacePageMemory.initial(mid: 1, defaults: defaults), "投稿")
    // A space without its own record follows the most recent tab choice.
    XCTAssertEqual(SpacePageMemory.initial(mid: 2, defaults: defaults), "投稿")
    SpacePageMemory.save("合集和系列", mid: 2, defaults: defaults)
    XCTAssertEqual(SpacePageMemory.initial(mid: 1, defaults: defaults), "投稿")
    XCTAssertEqual(SpacePageMemory.initial(mid: 2, defaults: defaults), "合集和系列")
    XCTAssertEqual(SpacePageMemory.initial(mid: 3, defaults: defaults), "合集和系列")
  }

  func testInvalidTabsAreIgnored() {
    let defaults = MemoryPreferences(values: ["space.selectedTab.7": "未知", "space.selectedTab.last": "不存在"])
    XCTAssertNil(SpacePageMemory.read(mid: 7, defaults: defaults))
    XCTAssertNil(SpacePageMemory.lastTab(defaults: defaults))
    XCTAssertEqual(SpacePageMemory.initial(mid: 7, defaults: defaults), "主页")
    SpacePageMemory.save("未知", mid: 7, defaults: defaults)
    XCTAssertNil(SpacePageMemory.read(mid: 7, defaults: defaults))
  }

  func testEveryTabCanBeRemembered() {
    let defaults = MemoryPreferences()
    for tab in SpacePageMemory.tabs {
      SpacePageMemory.save(tab, mid: 9, defaults: defaults)
      XCTAssertEqual(SpacePageMemory.initial(mid: 9, defaults: defaults), tab)
    }
  }
}
#endif
