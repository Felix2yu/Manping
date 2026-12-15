import ManpingCore
import SwiftUI

/// 稍后再看的两个来源：账号里的官方列表（最多 1000 条，可以增删），与 bili-history
/// 的待看台账（本地冷库，无上限，只有补回和移出）。两者不混排——官方列表的删除语义与
/// 台账的轮换语义放在一个列表里只会互相矛盾。
private enum LaterSource: Hashable {
  case account, backlog
}

struct M3ViewLaterPage: View {
  @ObservedObject var model: AppModel
  @StateObject private var collection: CollectionActionsModel
  @StateObject private var backlog: ViewLaterBacklogModel
  @State private var source: LaterSource = .account
  @State private var pendingAction: CollectionActionsModel.PendingAction?
  @State private var playbackError: String?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.watchHistory) private var watchHistory
  init(model: AppModel) {
    self.model = model
    _collection = StateObject(wrappedValue: CollectionActionsModel(model: model, page: .later))
    _backlog = StateObject(wrappedValue: ViewLaterBacklogModel(service: model.clientHistory))
    #if DEBUG
      // The 冷库 tab only exists once bili-history is configured; a fixture probe asks
      // for it directly so the layout can be captured without touching preferences.
      if DebugUIFixtures.laterBacklog { _source = State(initialValue: .backlog) }
      if DebugUIFixtures.laterBacklogSelection { _source = State(initialValue: .backlog) }
    #endif
  }
  var body: some View {
    VStack(spacing: 0) {
      if source == .backlog {
        ViewLaterBacklogView(model: backlog, app: model)
      } else {
        accountContent
      }
    }.foregroundStyle(Theme.text(scheme))
      .pageToolbar(title: "稍后再看", subtitle: subtitle, segments: sourceTabs,
        refreshing: isRefreshing, refresh: refresh) { toolbarActions }
      .overlay {
        if source == .account, let pendingAction {
          M3CollectionConfirmation(title: pendingAction.clearsAll ? "清空稍后再看？" : pendingAction.removesWatched ? "移除 \(pendingAction.count) 个已看视频？" : "移除 \(pendingAction.count) 个视频？",
            detail: pendingAction.clearsAll ? "这会移除账号中的全部稍后再看视频，包括尚未加载的内容。" : pendingAction.removesWatched ? "这些视频已看完或播放进度至少 50%，将从稍后再看中移除。" : "所选视频将从稍后再看中移除。",
            actionTitle: pendingAction.clearsAll ? "清空" : "移除") {
              let confirmed = pendingAction
              self.pendingAction = nil
              Task { await collection.perform(confirmed) }
            } cancel: { self.pendingAction = nil }
        }
      }
      .task(id: taskKey) {
        switch source {
        case .account: await collection.start()
        case .backlog: await backlog.start()
        }
      }
      .onChange(of: source) { _, value in
        // 两个来源各有一套未确认的操作：切走时丢弃，避免在另一个列表上被确认。
        pendingAction = nil; playbackError = nil
        if value == .backlog { collection.stop() }
      }
      .onChange(of: model.hasArchiveServer) { _, available in
        // 关掉 bili-history 后冷库入口已经消失，把来源收回官方列表，避免继续请求。
        if !available, source == .backlog { source = .account }
      }
      .onChange(of: collection.actionContextGeneration) { _, _ in pendingAction = nil }
      .onChange(of: collection.identityVersion) { _, _ in pendingAction = nil; playbackError = nil }
      .onDisappear { pendingAction = nil; collection.stop() }
  }

  /// 官方列表的列表体；冷库在 `ViewLaterBacklogView` 里。
  @ViewBuilder private var accountContent: some View {
    if let playbackError {
      InlineErrorText(message: playbackError).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.vertical, 8)
    }
    if let notice = collection.playAllNotice {
      M3PlayAllNoticeBar(notice: notice, playLoaded: {
        collection.playLoaded { await open($0) }
      }, dismiss: collection.dismissPlayAllNotice)
    }
    if let notice = collection.watchScanNotice {
      InlineErrorText(message: notice).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.vertical, 8)
    }
    M3CollectionResults(collection: collection, model: model, emptyTitle: "稍后再看是空的", performanceTarget: "later") {
      pendingAction = collection.prepareRemoval([$0])
    }
  }

  private var sourceTabs: AnyView? {
    guard model.hasArchiveServer else { return nil }
    return AnyView(SegmentedTabs(
      options: [(LaterSource.account, "官方列表"), (LaterSource.backlog, "待看冷库")],
      selection: Binding(get: { source }, set: { source = $0 })))
  }

  @ViewBuilder private var toolbarActions: some View {
    if source == .backlog {
      M3CollectionButton(title: backlog.isSyncing ? "正在同步…" : "同步并维护",
        icon: backlog.isSyncing ? "hourglass" : "arrow.triangle.2.circlepath", toolbar: true) {
          Task { await backlog.syncNow() }
        }
        .disabled(backlog.isBusy || backlog.unsupported)
        .help("先拉官方列表，再按水位腾位。和服务器每 30 分钟的定时任务完全相同。")
      M3CollectionButton(title: "粘贴导入", icon: "square.and.arrow.down.on.square", toolbar: true) {
        backlog.beginImport()
      }
      .disabled(backlog.isBusy || backlog.unsupported)
      .help("把 BV 号或视频链接粘进来，先落到冷库，有名额时同时加进官方列表。")
      M3CollectionButton(title: backlog.isSelecting ? "退出多选" : "多选", icon: "checkmark.square",
        selected: backlog.isSelecting, toolbar: true) {
          backlog.toggleSelectionMode()
        }
        .disabled(backlog.items.isEmpty || backlog.isMutating)
        .help("勾选还在官方列表里的视频，批量把名额腾出来。")
    } else {
      M3PlayAllButton(collection: collection) { playAll() }
      M3CollectionButton(title: collection.isScanningWatched ? "扫描中…" : "移除已看",
        icon: collection.isScanningWatched ? "hourglass" : "eye.slash", toolbar: true) {
          Task {
            if let action = await collection.prepareWatchedRemoval(watchHistory: watchHistory) {
              pendingAction = action
            }
          }
        }
        .disabled(collection.entries.isEmpty || collection.isLoading
          || collection.isMutating || collection.isScanningWatched)
        .help("从整份稍后再看列表移除已看视频：已看完或播放进度至少 50%。")
      M3CollectionFilterMenus(collection: collection)
      M3CollectionButton(title: collection.isSelecting ? "退出多选" : "多选", icon: "checkmark.square", selected: collection.isSelecting, toolbar: true) {
        collection.toggleSelectionMode()
      }.disabled(collection.entries.isEmpty || collection.isMutating)
      if collection.isSelecting {
        M3CollectionButton(title: "移除所选", icon: "trash", destructive: true, toolbar: true) {
          pendingAction = collection.prepareRemoval(collection.removableSelected)
        }
          .disabled(collection.removableSelected.isEmpty || collection.isLoading || collection.isMutating)
      }
      M3CollectionButton(title: "清空", icon: "trash", destructive: true, toolbar: true) { pendingAction = collection.prepareClearAll() }
        .disabled(collection.entries.isEmpty || collection.isLoading || collection.isMutating)
    }
  }

  private var isRefreshing: Bool {
    source == .backlog ? backlog.isLoading : collection.isLoading && !collection.entries.isEmpty
  }

  private func refresh() {
    switch source {
    case .backlog: Task { await backlog.refresh() }
    case .account: Task { await collection.refresh() }
    }
  }

  /// Re-reading has to follow the source: the account list is cached per account and
  /// the backlog page belongs to this visit only.
  private var taskKey: String {
    "\(source == .backlog ? "backlog" : "account"):\(model.refreshToken)"
  }

  /// The count the list has, and how much of it the conditions leave in sight.
  private var subtitle: String? {
    if source == .backlog {
      guard let stats = backlog.stats else { return backlog.total > 0 ? "\(backlog.total) 条待看台账" : nil }
      return "热区 \(stats.hotCount)/\(stats.capacity) · 冷库 \(stats.coldCount) 条"
    }
    guard collection.total > 0 else { return nil }
    if collection.criteria.isEmpty { return "\(collection.total) 个视频" }
    return "匹配 \(collection.visibleEntries.count) / 共 \(collection.total) 个视频"
  }

  /// Reads the whole list (not only the scrolled part), then plays it as one queue. Under
  /// conditions the queue is the matches instead, in the order they are shown.
  private func playAll() {
    playbackError = nil
    if collection.criteria.isEmpty { collection.playAll { await open($0) } }
    else { collection.playVisible { await open($0) } }
  }
  /// Starts the queue; false when it could not or the list went stale before it changed (the
  /// reason is shown unless the account changed). A note such as a cut-short list goes with
  /// the queue and is shown beside the player.
  private func open(_ handoff: PlaylistHandoff) async -> Bool {
    do { try await model.openPlaylist(handoff); return true }
    catch is CancellationError { return false }
    catch {
      let current = await model.service.authSnapshot()
      let expected = handoff.identity
      if current.epoch == expected.epoch, current.identityRevision == expected.identityRevision { playbackError = error.localizedDescription }
      return false
    }
  }
}
