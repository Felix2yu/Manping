import ManpingCore
import Foundation
import SwiftUI

enum MomentFeedSection: String, CaseIterable { case video = "视频", comprehensive = "综合" }

/// 动态页被上层页面替换时的完整现场：列表、游标、缓冲区、互动状态与浏览位置。
/// 只在内存中保留，随 AppModel 一起释放；不会跨登录身份复用。
struct MomentFeedSnapshot {
  var section: MomentFeedSection
  var selectedUserID: Int64?
  var items: [RPCDynamic]
  var users: [RPCDynamicProfile]
  var readUsers: Set<Int64>
  var offset = ""
  var baseline = ""
  var pendingItems: [(item: RPCDynamic, identity: AuthSnapshot)] = []
  var knownIDs: Set<String> = []
  var remoteHasMore = false
  var hasMore = true
  var error: String?
  var mutationError: String?
  var likedOverrides: [String: Bool] = [:]
  var likeCounts: [String: Int64] = [:]
  var stateIdentities: [String: AuthSnapshot] = [:]
  var identityVersion = 0
  var viewport: CGSize?
  var batchSize = 2
  /// 离开时请求仍在进行（加载中的状态）：回到页面后补一次请求，否则游标会停在半页上。
  var resumeLoad = false
  var scrollOffset: CGPoint?
}

@MainActor final class MomentFeedModel: ObservableObject {
  @Published private(set) var section: MomentFeedSection
  @Published private(set) var selectedUserID: Int64?
  @Published private(set) var items: [RPCDynamic] = []
  @Published private(set) var users: [RPCDynamicProfile] = []
  @Published private(set) var readUsers: Set<Int64> = []
  @Published private(set) var loading = false
  @Published private(set) var hasMore = true
  @Published private(set) var error: String?
  @Published private(set) var mutationError: String?
  @Published private(set) var busy: Set<String> = []
  @Published private(set) var likedOverrides: [String: Bool] = [:]
  @Published private(set) var likeCounts: [String: Int64] = [:]
  @Published private(set) var identityVersion = 0
  private let auth: BiliService
  private let rpc: (any BiliRPCService)?
  private let operations: MomentOperationsService?
  private var offset = ""
  private var baseline = ""
  private var pendingItems: [(item: RPCDynamic, identity: AuthSnapshot)] = []
  private var knownIDs = Set<String>()
  private var remoteHasMore = false
  private var viewport: CGSize?
  private var batchSize = 2
  private static let estimatedFullCardHeight: CGFloat = 280
  private var generation = UUID()
  private var requestVersion = UUID()
  private var stateIdentities: [String: AuthSnapshot] = [:]
  private var flight: Task<Void, Never>?
  private var writes: [String: Task<Void, Never>] = [:]
  private var observer: Task<Void, Never>?
  private var identity: AuthIdentityEvent?
  private var active = false
  private var resumeLoad = false
  private weak var cacheOwner: AppModel?

  init(model: AppModel) {
    cacheOwner = model
    auth = model.service; rpc = try? model.standardRPCService()
    section = MomentFeedSection(rawValue: PerformanceEnvironment.defaults.string(forKey: "moment.lastSection") ?? "") ?? .video
    if let transport = model.libraryRPCTransport {
      operations = MomentOperationsService(auth: model.service, transport: transport, installationID: "ui-fixture")
    } else {
      let installationID = InstallationIdentity.rpc
      operations = try? MomentOperationsService(auth: model.service, installationID: installationID)
    }
    let auth = self.auth
    observer = Task { [weak self] in
      for await event in await auth.identityEvents() {
        guard let self, !Task.isCancelled else { return }
        let previous = self.identity; self.identity = event
        let changed = previous.map {
          $0.epoch != event.epoch || $0.identityRevision != event.identityRevision
        } ?? self.stateIdentities.values.contains {
          $0.epoch != event.epoch || $0.identityRevision != event.identityRevision
        }
        if changed {
          let wasActive = self.active
          let hadRows = !self.items.isEmpty || !self.stateIdentities.isEmpty
          // 身份变化后旧的动态（包括缓存）属于另一个账号，不能返回时原样恢复。
          self.cacheOwner?.momentFeedCache = nil
          self.reset(clearUsers: true); self.selectedUserID = nil; self.readUsers = []
          self.identityVersion += 1
          if wasActive {
            self.active = true; await self.loadNext()
          } else if hadRows {
            self.error = "登录状态已变化，请刷新动态。"
          }
        }
      }
    }
  }
  deinit {
    observer?.cancel(); flight?.cancel()
    for task in writes.values { task.cancel() }
    if let operations { Task { await operations.shutdown() } }
  }
  func suspend() {
    // 被上层页面盖住或被替换时，正在飞的请求会被取消；记住需要补一次，而不是把列表清空。
    if flight != nil { resumeLoad = true }
    active = false; requestVersion = UUID()
    flight?.cancel(); flight = nil; loading = false
  }
  func cancel() {
    suspend()
    generation = UUID()
    for task in writes.values { task.cancel() }
    writes = [:]; busy = []; stateIdentities = [:]
  }
  func activate() async {
    active = true
    let shouldResume = resumeLoad && error == nil && hasMore
    resumeLoad = false
    if (items.isEmpty && error == nil && hasMore) || shouldResume { await loadNext() }
  }
  func updateViewport(_ size: CGSize) {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
    viewport = size
    updateBatchSize()
    if active, !loading, !pendingItems.isEmpty, items.count < batchSize {
      appendNextBatch(limit: batchSize - items.count)
    }
  }
  private func updateBatchSize() {
    guard let viewport else { return }
    let newBatchSize: Int
    if section == .video {
      newBatchSize = MomentVideoGridMetrics.batchSize(for: viewport)
    } else {
      let contentHeight = max(1, viewport.height - 2 * Theme.gridPadding)
      let rows = max(1, Int(ceil(contentHeight / Self.estimatedFullCardHeight)))
      newBatchSize = max(2, rows * 2)
    }
    guard batchSize != newBatchSize else { return }
    batchSize = newBatchSize
  }
  private func reset(clearUsers: Bool) {
    cancel(); items = []; offset = ""; baseline = ""; hasMore = true
    pendingItems = []; knownIDs = []; remoteHasMore = false; resumeLoad = false
    error = nil; mutationError = nil; likedOverrides = [:]; likeCounts = [:]
    cacheOwner?.momentFeedCache = nil
    if clearUsers { users = [] }
  }
  func start(section: MomentFeedSection? = nil) async {
    if let section { self.section = section }
    updateBatchSize()
    reset(clearUsers: true); selectedUserID = nil; active = true
    await loadNext()
  }
  func select(section: MomentFeedSection) async {
    guard self.section != section else { return }
    self.section = section
    updateBatchSize()
    reset(clearUsers: true); selectedUserID = nil; active = true
    PerformanceEnvironment.defaults.set(section.rawValue, forKey: "moment.lastSection")
    await loadNext()
  }
  func selectUser(_ mid: Int64?) async {
    guard section == .comprehensive, selectedUserID != mid,
      mid == nil || users.contains(where: { $0.id == mid }) else { return }
    reset(clearUsers: false); selectedUserID = mid; active = true
    await loadNext()
    if let mid, error == nil { readUsers.insert(mid) }
  }
  #if DEBUG
  func debugRestore(_ page: RPCDynamicPage) {
    reset(clearUsers: true)
    items = page.items; users = page.users; offset = page.historyOffset
    baseline = page.updateBaseline; hasMore = page.hasMore
    knownIDs = Set(page.items.map(\.id)); remoteHasMore = page.hasMore
  }
  #endif

  /// 离开动态页前调用：`suspend()` 停掉在飞的请求，其余现场原样打包。
  func makeSnapshot(scrollOffset: CGPoint?) -> MomentFeedSnapshot {
    MomentFeedSnapshot(section: section, selectedUserID: selectedUserID, items: items,
      users: users, readUsers: readUsers, offset: offset, baseline: baseline,
      pendingItems: pendingItems, knownIDs: knownIDs, remoteHasMore: remoteHasMore,
      hasMore: hasMore, error: error, mutationError: mutationError,
      likedOverrides: likedOverrides, likeCounts: likeCounts, stateIdentities: stateIdentities,
      identityVersion: identityVersion, viewport: viewport, batchSize: batchSize,
      resumeLoad: resumeLoad, scrollOffset: scrollOffset)
  }

  /// 返回动态页时直接落回离开前的列表与游标，不触发任何网络请求。
  func restore(_ snapshot: MomentFeedSnapshot) {
    cancel()
    section = snapshot.section
    selectedUserID = snapshot.selectedUserID
    items = snapshot.items
    users = snapshot.users
    readUsers = snapshot.readUsers
    offset = snapshot.offset
    baseline = snapshot.baseline
    pendingItems = snapshot.pendingItems
    knownIDs = snapshot.knownIDs
    remoteHasMore = snapshot.remoteHasMore
    hasMore = snapshot.hasMore
    error = snapshot.error
    mutationError = snapshot.mutationError
    likedOverrides = snapshot.likedOverrides
    likeCounts = snapshot.likeCounts
    stateIdentities = snapshot.stateIdentities
    identityVersion = snapshot.identityVersion
    viewport = snapshot.viewport
    batchSize = snapshot.batchSize
    resumeLoad = snapshot.resumeLoad
    active = true
  }

  func refresh() async {
    let refreshUsers = selectedUserID == nil
    reset(clearUsers: refreshUsers); active = true
    await loadNext()
  }
  func loadNext() async {
    guard active, !loading, hasMore else { return }
    resumeLoad = false
    let revision = generation; let requestRevision = UUID(); requestVersion = requestRevision
    let offset = self.offset; let baseline = self.baseline
    let section = self.section; let mid = selectedUserID
    loading = true; error = nil
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try Task.checkCancellation()
        if pendingItems.isEmpty {
          guard let rpc else { throw BiliError.dependency("无法初始化动态服务") }
          let initial = await auth.authSnapshot()
          let snapshot = try await auth.authorizeAppInteraction(expectedIdentity: initial)
          let query: RPCDynamicQuery = mid.map { .userAll(mid: $0, offset: offset) }
            ?? (section == .video ? .video(offset: offset, baseline: baseline) : .all(offset: offset, baseline: baseline))
          let page = try await rpc.dynamics(query)
          let current = await auth.authSnapshot()
          try Task.checkCancellation()
          guard generation == revision, requestVersion == requestRevision, sameIdentity(snapshot, current) else { throw CancellationError() }
          let incoming = page.items.filter {
            guard !$0.id.isEmpty else { return false }
            if section == .video && mid == nil {
              switch $0.content { case .video, .episode: break; default: return false }
            }
            return knownIDs.insert($0.id).inserted
          }
          pendingItems = incoming.map { (item: $0, identity: current) }
          if mid == nil && offset.isEmpty {
            var userIDs = Set<Int64>()
            users = page.users.filter { $0.id > 0 && userIDs.insert($0.id).inserted }
          }
          self.offset = page.historyOffset; self.baseline = page.updateBaseline
          remoteHasMore = page.hasMore && !page.historyOffset.isEmpty && page.historyOffset != offset
        }
        try Task.checkCancellation()
        guard generation == revision, requestVersion == requestRevision else { throw CancellationError() }
        appendNextBatch()
      } catch is CancellationError {
      } catch {
        guard generation == revision, requestVersion == requestRevision else { return }
        self.error = Self.message(error)
      }
      guard generation == revision, requestVersion == requestRevision else { return }
      loading = false; flight = nil
    }
    flight = task
    await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
  }
  private func appendNextBatch(limit: Int? = nil) {
    let count = min(limit ?? batchSize, pendingItems.count)
    let batch = pendingItems.prefix(count)
    pendingItems.removeFirst(count)
    items.append(contentsOf: batch.map(\.item))
    for entry in batch { stateIdentities[entry.item.id] = entry.identity }
    hasMore = !pendingItems.isEmpty || remoteHasMore
  }
  func isLiked(_ item: RPCDynamic) -> Bool { likedOverrides[item.id] ?? item.liked }
  func likeCount(_ item: RPCDynamic) -> Int64 { likeCounts[item.id] ?? item.likes }
  func canLike(_ item: RPCDynamic) -> Bool {
    (Int64(item.id) ?? 0) > 0 && (item.author?.mid ?? 0) > 0 && operations != nil
      && stateIdentities[item.id] != nil && !busy.contains(item.id)
  }
  func toggleLike(_ item: RPCDynamic, requiresLogin: @escaping () -> Void) async {
    guard canLike(item), let dynamicID = Int64(item.id), let authorID = item.author?.mid,
      let expected = stateIdentities[item.id], let operations else { return }
    guard expected.token != nil else { requiresLogin(); return }
    let revision = generation; let target = !isLiked(item)
    let previousCount = likeCount(item)
    // 点击即反馈：先落到本地状态，提交结果只负责确认或回滚，不再等网络回写图标与计数。
    likedOverrides[item.id] = target
    likeCounts[item.id] = max(0, previousCount + (target ? 1 : -1))
    busy.insert(item.id); mutationError = nil
    let task = Task { @MainActor [weak self, auth] in
      do {
        let snapshot = try await auth.authorizeAppInteraction(expectedIdentity: expected)
        try Task.checkCancellation()
        guard let self, self.generation == revision, self.sameIdentity(expected, snapshot) else {
          throw CancellationError()
        }
        try await operations.setLiked(dynamicID: dynamicID, authorID: authorID,
          liked: target, expectedIdentity: snapshot)
        // 请求已提交成功：即便随后身份或页面发生变化，也要保留乐观状态并解除忙碌。
        let current = await auth.authSnapshot()
        if self.generation == revision, self.sameIdentity(snapshot, current) {
          self.stateIdentities[item.id] = snapshot
        }
        self.busy.remove(item.id); self.writes[item.id] = nil
      } catch {
        guard let self, self.generation == revision else { return }
        // CancellationError 可能发生在请求发出之后、后端已生效，保留乐观状态以免界面与服务端相反。
        if !(error is CancellationError) {
          self.likedOverrides[item.id] = !target
          self.likeCounts[item.id] = previousCount
        }
        self.busy.remove(item.id); self.writes[item.id] = nil
        if Self.needsLogin(error) { requiresLogin() }
        else if !(error is CancellationError) { self.mutationError = Self.message(error) }
      }
    }
    writes[item.id] = task
    await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
  }
  private func sameIdentity(_ a: AuthSnapshot, _ b: AuthSnapshot) -> Bool {
    a.epoch == b.epoch && a.identityRevision == b.identityRevision && a.token?.mid == b.token?.mid
  }
  private static func needsLogin(_ error: Error) -> Bool {
    if let value = error as? AuthFailure, case .needsLogin = value { return true }
    if let value = error as? BiliRPCError, case .needsLogin = value { return true }
    return false
  }
  private static func message(_ error: Error) -> String {
    needsLogin(error) ? "请先登录账号，再查看或操作动态。" : error.localizedDescription
  }
}
