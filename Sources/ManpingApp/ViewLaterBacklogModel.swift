import Foundation
import ManpingCore
import SwiftUI

/// 稍后再看的第二层：bili-history 的 待看冷库.
///
/// The official list is a 1000-item quota the account cannot grow, so the server
/// keeps it between two watermarks and sinks everything else into a local ledger.
/// This model reads that ledger and asks the server to 补回 / 移出 / 标已看完; it never
/// calls `/x/v2/history/toview/*` itself, because the server holds the cookies and
/// serialises every write behind one lock.
/// The one sheet the 冷库 page can show.
enum ViewLaterBacklogSheet: Identifiable {
  case meta(ViewLaterBacklogItem)
  case importLinks

  var id: String {
    switch self {
    case .meta(let item): "meta-\(item.bvid)"
    case .importLinks: "import"
    }
  }
}

@MainActor final class ViewLaterBacklogModel: ObservableObject {
  static let pageSize = 30

  @Published private(set) var items: [ViewLaterBacklogItem] = []
  @Published private(set) var total = 0
  @Published private(set) var stats: ViewLaterBacklogStats?
  @Published private(set) var isLoading = false
  @Published private(set) var isLoadingStats = false
  @Published private(set) var isMutating = false
  @Published private(set) var isSyncing = false
  @Published private(set) var isImporting = false
  @Published private(set) var hasMore = false
  @Published private(set) var error: String?
  @Published private(set) var actionError: String?
  @Published private(set) var notice: String?
  /// The server answered 404 for the 冷库 routes: it predates the feature.
  @Published private(set) var unsupported = false
  @Published var keyword = ""
  @Published private(set) var appliedKeyword = ""
  @Published private(set) var filter = ViewLaterBacklogFilter.all
  @Published private(set) var sort = ViewLaterBacklogSort.recentlyAdded
  @Published private(set) var busyBVID: String?
  /// One sheet at a time: the tag/note editor or the paste-import box. Two `.sheet`
  /// modifiers on one view fight each other, so both live behind this single value.
  @Published var sheet: ViewLaterBacklogSheet?
  @Published var importText = ""
  /// 多选只在「还在官方列表」的行上开勾选圈：批量移出对其余状态没有意义。
  @Published private(set) var isSelecting = false
  @Published private(set) var selected: Set<String> = []

  private let service: ClientHistoryService
  private var generation = UUID()
  private var nextPage = 1
  private var started = false

  init(service: ClientHistoryService) { self.service = service }

  var isEmpty: Bool { items.isEmpty }
  var isEmptyBecauseOfCriteria: Bool { !appliedKeyword.isEmpty || filter != .all }
  var isBusy: Bool { isMutating || isSyncing || isImporting }
  /// The selected rows that can actually give up their official slot; the batch uses
  /// this rather than `selected`, so a cold row in the selection is never sent.
  var evictableSelected: [String] {
    items.filter { $0.inHotList && selected.contains($0.bvid) }.map(\.bvid)
  }
  var selectableIDs: [String] { items.filter(\.inHotList).map(\.bvid) }
  /// 待回补 hint: rows sitting in the冷库 that the user can pull back.
  var coldCount: Int { stats?.coldCount ?? 0 }

  func start() async {
    guard !started else { return }
    started = true
    await refresh()
  }

  /// Reloads the strip and the first page. Actions are refused while it runs so a
  /// stale list cannot be mutated.
  func refresh() async {
    guard !isMutating, !isSyncing else { return }
    generation = UUID()
    let revision = generation
    isLoading = true; error = nil; actionError = nil; unsupported = false
    selected.removeAll()
    do {
      let stats = try await service.viewLaterBacklogStats()
      guard generation == revision else { return }
      self.stats = stats
    } catch {
      guard generation == revision else { return }
      if ClientHistoryService.isUnsupported(error) { unsupported = true; isLoading = false; return }
      // The list may still load even when the strip failed; keep the reason for the strip.
      stats = nil
      self.error = message(error)
    }
    await loadPage(1, revision: revision)
    guard generation == revision else { return }
    isLoading = false
  }

  func loadNext() async {
    guard hasMore, !isLoading, !isMutating, !isSyncing else { return }
    let revision = generation
    isLoading = true; error = nil
    await loadPage(nextPage, revision: revision)
    guard generation == revision else { return }
    isLoading = false
  }

  private func loadPage(_ page: Int, revision: UUID) async {
    do {
      let result = try await service.viewLaterBacklog(page: page, size: Self.pageSize,
        filter: filter, keyword: appliedKeyword, sort: sort)
      guard generation == revision else { return }
      let before = items.count
      if page <= 1 {
        items = deduplicated(result.list)
      } else {
        items = deduplicated(items + result.list)
      }
      total = result.total
      nextPage = page + 1
      // A page that brings nothing new ends the paging: a server whose total counts
      // rows the filters already excluded would otherwise be asked forever.
      let grew = page <= 1 ? !items.isEmpty : items.count > before
      hasMore = grew && items.count < result.total
      error = nil
    } catch {
      guard generation == revision else { return }
      if ClientHistoryService.isUnsupported(error) { unsupported = true; return }
      if page <= 1 { items = []; total = 0; hasMore = false }
      self.error = message(error)
    }
  }

  // MARK: 条件

  func search(_ text: String? = nil) async {
    let trimmed = (text ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
    keyword = trimmed
    guard appliedKeyword != trimmed || items.isEmpty else { return }
    appliedKeyword = trimmed
    await reload()
  }

  func clearSearch() async {
    keyword = ""; appliedKeyword = ""
    await reload()
  }

  func setFilter(_ value: ViewLaterBacklogFilter) async {
    guard filter != value else { return }
    filter = value
    await reload()
  }

  func setSort(_ value: ViewLaterBacklogSort) async {
    guard sort != value else { return }
    sort = value
    await reload()
  }

  func clearCriteria() async {
    keyword = ""; appliedKeyword = ""; filter = .all
    await reload()
  }

  private func reload() async {
    guard !isMutating, !isSyncing else { return }
    generation = UUID()
    let revision = generation
    items = []; total = 0; hasMore = false; nextPage = 1
    isLoading = true; error = nil; actionError = nil
    selected.removeAll()
    await loadPage(1, revision: revision)
    guard generation == revision else { return }
    isLoading = false
  }

  // MARK: 操作

  func restore(_ item: ViewLaterBacklogItem) async {
    guard !item.inHotList, item.state != .unavailable else { return }
    await mutate(item.bvid, verb: "补回") { [service] in
      try await service.restoreViewLaterBacklog([item.bvid])
    }
  }

  func evict(_ item: ViewLaterBacklogItem) async {
    guard item.inHotList else { return }
    await mutate(item.bvid, verb: "移出") { [service] in
      try await service.evictViewLaterBacklog([item.bvid])
    }
  }

  // MARK: 多选

  func toggleSelectionMode() {
    guard !isBusy else { return }
    isSelecting.toggle()
    if !isSelecting { selected.removeAll() }
    actionError = nil
  }

  func toggle(_ bvid: String) {
    guard isSelecting else { return }
    if selected.contains(bvid) { selected.remove(bvid) } else { selected.insert(bvid) }
  }

  func selectAllLoaded() { selected = Set(selectableIDs) }

  /// 批量移出: the server takes BV ids in one array, but a long selection would ride a
  /// single request well past its timeout, so it goes 100 at a time and reports once.
  func evictSelected() async {
    let ids = evictableSelected
    guard !ids.isEmpty, !isMutating, !isSyncing else { return }
    isMutating = true; actionError = nil; notice = nil
    defer { isMutating = false }
    var success = 0, failed = 0, reason = ""
    var failure: Error?
    var start = 0
    while start < ids.count {
      let chunk = Array(ids[start..<min(start + 100, ids.count)])
      do {
        let result = try await service.evictViewLaterBacklog(chunk)
        applyRows(result)
        success += result.success; failed += result.failed
        if reason.isEmpty { reason = result.results.first(where: { !$0.ok })?.reason ?? "" }
      } catch {
        failure = error
        break
      }
      start += 100
    }
    isSelecting = false; selected.removeAll()
    await refreshStatsOnly()
    if let failure {
      if ClientHistoryService.isUnsupported(failure) { unsupported = true } else { actionError = message(failure) }
      return
    }
    if failed > 0 {
      actionError = reason.isEmpty
        ? "移出 \(success) 个，\(failed) 个没成功。" : "移出 \(success) 个，\(failed) 个没成功：\(reason)"
    } else {
      notice = success > 1 ? "移出 \(success) 个视频。" : "已移出。"
    }
  }

  func consume(_ item: ViewLaterBacklogItem) async {
    guard item.state != .consumed else { return }
    await mutate(item.bvid, verb: "标记已看完") { [service] in
      try await service.consumeViewLaterBacklog([item.bvid])
    }
  }

  func togglePin(_ item: ViewLaterBacklogItem) async {
    guard !isMutating else { return }
    isMutating = true; busyBVID = item.bvid; actionError = nil; notice = nil
    defer { isMutating = false; busyBVID = nil }
    let pinned = !item.pinned
    let priority = pinned ? max(item.priority, 10) : 0
    do {
      let result = try await service.pinViewLaterBacklog(item.bvid, pinned: pinned, priority: priority)
      update(item.bvid) { row in
        row.pinned = result.pinned
        row.priority = result.priority
      }
      notice = pinned ? "已置顶，自动腾位会跳过它。" : "已取消置顶。"
    } catch { actionError = message(error) }
  }

  /// Saves 标签 / 备注. Returns nil on success, or the reason to show inside the sheet
  /// (the page's own notice bar is behind the sheet, so it cannot be used here).
  func saveMeta(_ item: ViewLaterBacklogItem, tags: String, note: String) async -> String? {
    guard !isMutating else { return "正在提交另一个操作，稍后再试。" }
    isMutating = true; busyBVID = item.bvid; actionError = nil; notice = nil
    defer { isMutating = false; busyBVID = nil }
    do {
      let trimmedTags = tags.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
      let result = try await service.setViewLaterBacklogMeta(item.bvid, tags: trimmedTags, note: trimmedNote)
      update(item.bvid) { row in
        row.tags = result.tags
        row.note = result.note
      }
      notice = trimmedTags.isEmpty && trimmedNote.isEmpty ? "已清空标签与备注。" : "已保存标签与备注。"
      sheet = nil
      return nil
    } catch {
      return message(error)
    }
  }

  /// 同步并维护: the same run the server's scheduled task performs.
  func syncNow() async {
    guard !isMutating, !isSyncing else { return }
    isSyncing = true; actionError = nil; notice = nil; error = nil
    do {
      let outcome = try await service.syncViewLaterBacklog()
      notice = outcome.summary
      await refresh()
    } catch {
      if ClientHistoryService.isUnsupported(error) { unsupported = true }
      else { actionError = message(error) }
    }
    isSyncing = false
  }

  /// Pasted BV links / share text. Returns nil on success, or the reason to show
  /// inside the sheet.
  func importLinks() async -> String? {
    let text = importText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "先粘贴至少一个 BV 号或视频链接。" }
    guard !isImporting else { return nil }
    isImporting = true; actionError = nil; notice = nil
    defer { isImporting = false }
    do {
      let result = try await service.importViewLaterBacklog(text)
      let added = result.results.filter(\.ok).count
      guard added > 0 else { return result.failureReason ?? "没有识别到可以导入的 BV 号。" }
      let failed = result.results.count - added
      notice = failed == 0 ? "已导入 \(added) 个视频。" : "已导入 \(added) 个，\(failed) 个失败。"
      importText = ""
      sheet = nil
      await refresh()
      return nil
    } catch {
      return message(error)
    }
  }

  func beginEditing(_ item: ViewLaterBacklogItem) { actionError = nil; sheet = .meta(item) }
  func beginImport() { actionError = nil; sheet = .importLinks }
  func dismissActionError() { actionError = nil }
  func dismissNotice() { notice = nil }

  private func mutate(_ bvid: String, verb: String,
    _ body: @escaping @MainActor () async throws -> ViewLaterBacklogMutation) async
  {
    guard !isMutating, !isSyncing else { return }
    isMutating = true; busyBVID = bvid; actionError = nil; notice = nil
    defer { isMutating = false; busyBVID = nil }
    do {
      let result = try await body()
      apply(result, verb: verb)
      await refreshStatsOnly()
    } catch {
      if ClientHistoryService.isUnsupported(error) { unsupported = true }
      else { actionError = message(error) }
    }
  }

  /// The state moves a mutation reports, without any user-facing message: a batch runs
  /// several calls and reports once for all of them.
  private func applyRows(_ result: ViewLaterBacklogMutation) {
    for row in result.results {
      guard let state = row.state else { continue }
      update(row.bvid) { item in item.stateRaw = state }
    }
    for bvid in result.evicted { update(bvid) { $0.stateRaw = ViewLaterBacklogState.cold.rawValue } }
  }

  /// Moves the rows the server reported. A 补回 that had to free a slot also says
  /// which videos went back to the cold pool; those rows change too, so the list on
  /// screen never disagrees with the server about where a video is.
  private func apply(_ result: ViewLaterBacklogMutation, verb: String) {
    applyRows(result)
    let failures = result.results.filter { !$0.ok }
    if let reason = failures.first?.reason, !reason.isEmpty {
      actionError = "\(verb)失败：\(reason)"
      if result.success > 0 { actionError = "\(verb) \(result.success) 个，\(result.failed) 个没成功：\(reason)" }
    } else {
      notice = result.success > 1 ? "\(verb) \(result.success) 个视频。" : "已\(verb)。"
    }
  }

  private func refreshStatsOnly() async {
    do { stats = try await service.viewLaterBacklogStats() }
    catch { if ClientHistoryService.isUnsupported(error) { unsupported = true } }
  }

  private func update(_ bvid: String, _ change: (inout ViewLaterBacklogItem) -> Void) {
    guard let index = items.firstIndex(where: { $0.bvid == bvid }) else { return }
    change(&items[index])
  }

  private func deduplicated(_ incoming: [ViewLaterBacklogItem]) -> [ViewLaterBacklogItem] {
    var known = Set<String>()
    return incoming.filter { known.insert($0.bvid).inserted }
  }

  private func message(_ error: Error) -> String {
    if error is CancellationError { return "" }
    return error.localizedDescription
  }
}
