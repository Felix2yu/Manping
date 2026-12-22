import Foundation
import ManpingCore

/// The tab an UP主 page opens on, remembered per user across launches;
/// a page without its own record falls back to the most recent tab.
@MainActor enum SpacePageMemory {
  static let tabs = ["主页", "投稿", "合集和系列", "动态"]
  static let defaultTab = "主页"
  private static let lastKey = "space.selectedTab.last"

  static func initial(mid: Int64, defaults: any PreferencesStore = PerformanceEnvironment.defaults) -> String {
    read(mid: mid, defaults: defaults) ?? lastTab(defaults: defaults) ?? defaultTab
  }

  static func read(mid: Int64, defaults: any PreferencesStore = PerformanceEnvironment.defaults) -> String? {
    valid(defaults.string(forKey: key(mid)))
  }

  static func lastTab(defaults: any PreferencesStore = PerformanceEnvironment.defaults) -> String? {
    valid(defaults.string(forKey: lastKey))
  }

  static func save(_ tab: String, mid: Int64, defaults: any PreferencesStore = PerformanceEnvironment.defaults) {
    guard tabs.contains(tab) else { return }
    defaults.set(tab, forKey: key(mid))
    defaults.set(tab, forKey: lastKey)
  }

  private static func valid(_ tab: String?) -> String? {
    guard let tab, tabs.contains(tab) else { return nil }
    return tab
  }

  private static func key(_ mid: Int64) -> String { "space.selectedTab.\(mid)" }
}

/// Shared by the page and its model checks so search changes one routing context.
@MainActor struct SpacePageSelection {
  var tab = "主页"
  var submitted = ""
  var selectedCollection: SpaceCollection?
  private(set) var searchRevision = UUID()

  init(tab: String = "主页", selectedCollection: SpaceCollection? = nil) {
    self.tab = tab; self.selectedCollection = selectedCollection
  }

  mutating func submit(_ keyword: String, library: LibraryModel) {
    // Invalidate playback and paging before SwiftUI starts the replacement task.
    library.cancel()
    submitted = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    selectedCollection = nil
    tab = "投稿"
    // Repeating the same query must still restart the cancelled library context.
    searchRevision = UUID()
  }

  func contentMode(mid: Int64, order: SpaceArchiveOrder, tid: Int, descending: Bool) -> LibraryModel.Mode {
    if let selectedCollection { return .collection(selectedCollection, descending) }
    if tab == "合集和系列" { return .collections(mid) }
    return .space(tab == "主页" ? SpaceArchiveQuery(mid: mid) :
      SpaceArchiveQuery(mid: mid, order: order, tid: tid, keyword: submitted))
  }
}
