import Foundation
import ManpingCore
import SwiftUI

/// Environment entry used by video cards to read the cached viewing state without
/// each card owning a network client. Nil outside the main window.
extension EnvironmentValues {
  @Entry var watchHistory: WatchHistoryStore? = nil
}

private enum HistoryError: LocalizedError {
  case badAddress, http(Int), api(String)
  var errorDescription: String? {
    switch self {
    case .badAddress: "服务器地址无效。"
    case .http(let code): "服务器返回错误（HTTP \(code)）。"
    case .api(let message): message.isEmpty ? "服务器返回了无法识别的数据。" : message
    }
  }
}

/// Talks to one bili-history server: batches cover queries so a screenful of cards
/// costs one request, and writes back the positions the player already reports to
/// Bilibili. Failures are silent on cards (no decimation by error badges) and only
/// surfaced by the settings window's 测试连接 button.
@MainActor final class WatchHistoryStore: ObservableObject {
  @Published private(set) var records: [String: WatchRecord] = [:]
  @Published private(set) var token = ""
  @Published var tokenDraft = ""
  @Published private(set) var testStatus: String?
  /// 地址已填写但格式不合法（normalizedBaseURL 返回 nil）。设置页据此给出可见提示，
  /// 而不是把「测试连接」直接禁用到用户无从得知原因。
  @Published private(set) var addressInvalid = false

  private(set) var enabled = false
  private(set) var baseURL = ""
  private var requested: Set<String> = []
  private var pending: Set<String> = []
  private var outbox: [String: ReportBody] = [:]
  private var sessions: [String: UUID] = [:]
  /// Sessions that already reported, per bvid: any send of a superseded one is dropped.
  private var seenSessions: [String: Set<UUID>] = [:]
  private var flushTask: Task<Void, Never>?
  private var reportTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private let cacheURL: URL?
  private let outboxURL: URL?
  private var storageGeneration: UInt64 = 0
  private let transport: @MainActor (URLRequest) async throws -> (Data, URLResponse)
  private var configuredOnce = false

  /// Bilibili's own history is the live increment; bili-history is the permanent base.
  private let fetchOfficial: @MainActor () async -> [String: WatchRecord]
  private var officialTask: Task<Void, Never>?
  /// An office Mac can stay off VPN for eight hours. Failures back off exponentially up to
  /// 30 minutes; a successful report or 测试连接 clears it immediately.
  private var failureCount = 0
  private var blockedUntil: Date?
  private var officialBlockedUntil: Date?
  private var persistTask: Task<Void, Never>?
  /// 每次写盘任务递增：旧任务返回时不回写，也不清除新任务的引用。
  private var persistGeneration: UInt64 = 0
  /// 令牌输入的防抖提交；逐字符写盘会让 configure 反复判定「地址变了」并清空缓存。
  private var tokenCommitTask: Task<Void, Never>?
  /// 用户在设置里填写的原始地址，用于在令牌提交时重算校验状态。
  private(set) var rawBaseURL = ""

  /// Shown in settings so a user off VPN understands where the marks come from.
  var serverStatus: String? {
    guard isBlocked else { return nil }
    return "bili-history 暂不可达，正在使用 B 站官方历史。连上网络后可点「测试连接」立即恢复。"
  }

  init(
    fetchOfficial: @escaping @MainActor () async -> [String: WatchRecord] = { [:] },
    cacheURL: URL? = WatchHistoryCache.fileURL(),
    outboxURL: URL? = nil,
    transport: @escaping @MainActor (URLRequest) async throws -> (Data, URLResponse) = {
      try await URLSession.shared.data(for: $0)
    }
  ) {
    self.fetchOfficial = fetchOfficial
    let resolvedOutboxURL = outboxURL ?? cacheURL.map {
      $0.deletingLastPathComponent().appendingPathComponent(
        $0.lastPathComponent.replacingOccurrences(of: "watch-history", with: "watch-history-outbox"))
    }
    self.cacheURL = cacheURL
    self.outboxURL = resolvedOutboxURL
    self.transport = transport
    if let cacheURL { records = WatchHistoryCache.load(from: cacheURL) }
    if let url = self.outboxURL,
      let data = try? Data(contentsOf: url),
      let saved = try? JSONDecoder().decode([String: ReportBody].self, from: data) {
      outbox = saved
    }
  }

  private var isBlocked: Bool {
    guard let blockedUntil else { return false }
    if Date() < blockedUntil { return true }
    self.blockedUntil = nil; failureCount = 0
    return false
  }

  var canConnect: Bool {
    guard enabled else { return false }
    return !(BiliHistoryConfig.normalizedBaseURL(baseURL) ?? "").isEmpty
  }

  /// Called from settings and at launch. The first call only adopts the settings; changing
  /// server or token afterwards means a different data set, so the saved cache is dropped.
  func configure(enabled: Bool, baseURL: String, token: String? = nil) {
    let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    let parsed = BiliHistoryConfig.normalizedBaseURL(baseURL)
    let normalized = parsed ?? ""
    // 区分「没填」与「填了但格式不对」，测试连接才能给出可操作的提示。
    rawBaseURL = raw
    addressInvalid = !raw.isEmpty && parsed == nil
    let nextToken = token ?? self.token
    let addressChanged = self.baseURL != normalized || self.token != nextToken
    let changed = self.enabled != enabled || addressChanged
    self.enabled = enabled
    self.baseURL = normalized
    self.token = nextToken
    if token == nil, tokenDraft != nextToken { tokenDraft = nextToken }
    guard changed else {
      if canConnect { flushOutbox() }
      return
    }
    let shouldDropCache = configuredOnce && addressChanged
    configuredOnce = true
    guard shouldDropCache else {
      if canConnect { flushOutbox() }
      return
    }
    storageGeneration &+= 1
    flushTask?.cancel(); flushTask = nil
    reportTask?.cancel(); reportTask = nil
    retryTask?.cancel(); retryTask = nil
    officialTask?.cancel(); officialTask = nil
    archiveSyncTask?.cancel(); archiveSyncTask = nil; archiveSynced = false; syncSince = 0; batchReportUnavailable = false
    pending.removeAll(); requested.removeAll(); outbox.removeAll(); records.removeAll(); sessions.removeAll(); seenSessions.removeAll(); testStatus = nil
    failureCount = 0; blockedUntil = nil
    persistOutbox()
    persist(immediate: true)
    flushOutbox()
  }

  /// Wipes the on-disk states so the next appearance of each card reads the server again.
  func clearCache() {
    storageGeneration &+= 1
    flushTask?.cancel(); flushTask = nil
    reportTask?.cancel(); reportTask = nil
    retryTask?.cancel(); retryTask = nil
    officialTask?.cancel(); officialTask = nil
    archiveSyncTask?.cancel(); archiveSyncTask = nil; archiveSynced = false; syncSince = 0; batchReportUnavailable = false
    pending.removeAll(); requested.removeAll(); records.removeAll(); sessions.removeAll(); seenSessions.removeAll()
    failureCount = 0; blockedUntil = nil
    refreshOfficial(force: true)
    flushOutbox()
    persist(immediate: true)
  }

  /// One task owns the disk write. A screenful of cards and a 30-second report otherwise
  /// rewrite the whole (unbounded) cache on the main actor several times per minute.
  /// JSON 编码与原子写是纯 I/O，放到 utility 线程；回到主线程时只在快照内容确实变化时
  /// 才赋给 `@Published`，避免每次心跳/合并都发一次 objectWillChange 让整屏卡片重算。
  private func persist(immediate: Bool = false) {
    guard let cacheURL else { return }
    if immediate {
      // 设置变更、清缓存、播放器退出要立刻落盘，保留同步语义；这类调用低频，不在滚动路径上。
      // save 原样返回快照，不必再赋给 records 触发一次无谓发布。
      persistTask?.cancel(); persistTask = nil
      persistGeneration &+= 1
      _ = WatchHistoryCache.save(records, to: cacheURL)
      return
    }
    guard persistTask == nil else { return }
    persistGeneration &+= 1
    let generation = persistGeneration
    let storageGeneration = self.storageGeneration
    persistTask = Task { [weak self] in
      guard let self else { return }
      try? await Task.sleep(for: .milliseconds(800))
      // 快照必须在写盘时刻从当前状态取：等待期间查询合并或心跳可能产生更新的状态，
      // 用排程时的旧快照回写会让「已看」标记在刷新后消失。
      guard !Task.isCancelled, self.storageGeneration == storageGeneration,
        self.persistGeneration == generation else { return }
      let snapshot = self.records
      let data = await Task.detached(priority: .utility) { try? JSONEncoder().encode(snapshot) }.value
      // 编码期间可能换地址/清缓存；代际失效时连文件也不能再写。
      guard !Task.isCancelled, self.storageGeneration == storageGeneration,
        self.persistGeneration == generation, let data else { return }
      _ = WatchHistoryCache.write(data, to: cacheURL)
      let changed = self.records != snapshot
      self.persistTask = nil
      if changed { self.persist() }
    }
  }

  /// 会话级一次性把归档里所有已看完/已看过的状态并入已读缓存。卡片按需 query 只能覆盖
  /// 当前滚到的那一屏：早期视频从不 onAppear，就永远得不到标记。归档分页读取本身很快，
  /// 一次会话拉一遍即可把永久历史基线补全；合并按 view_at 取新，不会覆盖本机刚开始的播放。
  private var archiveSyncTask: Task<Void, Never>?
  private var archiveSynced = false
  /// Newest view_at already confirmed from the server; sent as `since` on the
  /// next sync so an incremental refresh transfers only changed records.
  private var syncSince: Int64 = 0

  /// Fetches the server's aggregate watch state in one request. The old approach
  /// paged through the entire archive (356 requests in a 35k-row library) just to
  /// reconstruct the same map locally; `/watch-progress/sync` returns one entry
  /// per bvid with only the four fields a cover needs.
  /// `service` is only used when the server is too old to have /watch-progress/sync:
  /// in that case the legacy path pages through the archive once and merges the
  /// same four fields locally. New servers answer in a single request.
  func syncArchiveIfNeeded(_ service: ClientHistoryService? = nil) {
    guard canConnect, !archiveSynced, archiveSyncTask == nil else { return }
    archiveSynced = true
    let generation = storageGeneration
    archiveSyncTask = Task { [weak self] in
      guard let self else { return }
      let since = self.syncSince
      let records: [WatchRecord]
      var newest = since
      do {
        let page: SyncResponse.SyncData
        do {
          page = try await self.sendSync(since: since)
        } catch HistoryError.http(404) {
          // Older bili-history has no aggregate endpoint: fall back to one
          // archive pass. This is slower but keeps old deployments working.
          guard let service else { return }
          let legacy = await self.legacySync(service)
          records = legacy.records
          newest = max(newest, legacy.newest)
          self.applySync(records: records, newest: newest, generation: generation)
          self.archiveSyncTask = nil
          return
        }
        records = page.records
        if let serverAt = page.serverAt, serverAt > newest { newest = serverAt }
      } catch {
        // A failed sync leaves the cache intact; the next session retries.
        self.archiveSyncTask = nil
        return
      }
      self.applySync(records: records, newest: newest, generation: generation)
      self.archiveSyncTask = nil
    }
  }

  private func applySync(records: [WatchRecord], newest: Int64, generation: UInt64) {
    guard !Task.isCancelled, generation == self.storageGeneration else { return }
    var updated = self.records
    var latest = newest
    for record in records where !record.bvid.isEmpty {
      let candidate = WatchHistoryMerge.choose(updated[record.bvid], record)
      if updated[record.bvid] != candidate { updated[record.bvid] = candidate }
      if record.viewAt > latest { latest = record.viewAt }
    }
    self.syncSince = latest
    if updated != self.records { self.records = updated }
    self.persist()
  }

  /// Legacy fallback for servers predating /watch-progress/sync. Pages through
  /// the archive once (dedupe keeps one row per bvid) and keeps the newest state.
  private func legacySync(_ service: ClientHistoryService) async -> (records: [WatchRecord], newest: Int64) {
    var cursor: Int64 = 0
    var bvid: String? = nil
    var merged: [String: WatchRecord] = [:]
    var pages = 0
    var newest: Int64 = 0
    while pages < 1000 {
      guard !Task.isCancelled else { break }
      do {
        let page = try await service.history(cursor: cursor, cursorBvid: bvid, dedupe: true, limit: 100)
        for item in page.records where !item.bvid.isEmpty {
          let record = WatchRecord(bvid: item.bvid, watched: true, progress: item.progress,
            duration: item.duration, finished: item.finished, viewAt: item.viewAt)
          merged[item.bvid] = WatchHistoryMerge.choose(merged[item.bvid], record)
          if item.viewAt > newest { newest = item.viewAt }
        }
        guard page.next != 0, page.next != cursor else { break }
        cursor = page.next
        bvid = page.nextBvid
        pages += 1
      } catch { break }
    }
    return (Array(merged.values), newest)
  }

  /// Re-runs the aggregate sync with the current `since` baseline, e.g. after a
  /// manual 测试连接 clears the backoff.
  func refreshArchiveSync() {
    archiveSynced = false
    syncArchiveIfNeeded()
  }

  private struct SyncResponse: Decodable {
    let status: String
    let message: String?
    let data: SyncData?
    struct SyncData: Decodable {
      let records: [WatchRecord]
      let next: Int64?
      let hasMore: Bool?
      let serverAt: Int64?
      enum CodingKeys: String, CodingKey {
        case records, next
        case hasMore = "has_more"
        case serverAt = "server_at"
      }
    }
  }

  private func sendSync(since: Int64) async throws -> SyncResponse.SyncData {
    let data = try await send(path: "sync", body: ["since": since])
    let decoded = try JSONDecoder().decode(SyncResponse.self, from: data)
    guard decoded.status == "success", let payload = decoded.data else {
      throw HistoryError.api(decoded.message ?? "")
    }
    return payload
  }

  private func loadOutbox() -> [String: ReportBody] {
    guard let outboxURL,
      let data = try? Data(contentsOf: outboxURL),
      let saved = try? JSONDecoder().decode([String: ReportBody].self, from: data) else { return [:] }
    return saved
  }

  private func persistOutbox() {
    guard let outboxURL else { return }
    do {
      try FileManager.default.createDirectory(at: outboxURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(outbox).write(to: outboxURL, options: .atomic)
    } catch {
      // Records remain queued in memory and are persisted again after the next outcome.
    }
  }

  private func noteSuccess() { failureCount = 0; blockedUntil = nil }

  private func noteFailure() {
    failureCount += 1
    blockedUntil = Date().addingTimeInterval(BiliHistoryConfig.backoffSeconds(afterFailures: failureCount))
    scheduleRetry()
  }

  private func scheduleRetry() {
    retryTask?.cancel()
    let delay = BiliHistoryConfig.backoffSeconds(afterFailures: failureCount)
    retryTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard let self, !Task.isCancelled else { return }
      self.blockedUntil = nil
      await self.flushPending()
      self.flushOutbox()
    }
  }

  func setTokenDraft(_ value: String) {
    tokenDraft = value
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    tokenCommitTask?.cancel()
    // 停顿后再提交：逐字符写盘会触发 configure 判定「地址变了」，把观看状态缓存反复清空。
    tokenCommitTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(600))
      guard let self, !Task.isCancelled else { return }
      self.commitToken(trimmed)
    }
  }

  private func commitToken(_ trimmed: String) {
    guard BiliHistoryConfig.writeToken(trimmed) else {
      testStatus = "令牌未能保存，请检查本机存储权限。"
      return
    }
    configure(enabled: enabled, baseURL: rawBaseURL, token: trimmed)
  }

  /// A card asks for its state on appear; requests from one screen coalesce. Cached records are
  /// shown right away but are revalidated once per launch, so another Mac's newer progress
  /// arrives on the next launch instead of being hidden by a stale disk entry forever.
  func request(_ bvid: String) {
    guard canConnect, !bvid.isEmpty,
      !requested.contains(bvid), !pending.contains(bvid) else { return }
    ensureOfficialLoaded()
    pending.insert(bvid)
    guard !isBlocked else { return }
    if pending.count >= 100 { flushTask?.cancel(); flushTask = nil; Task { await self.flushPending() }; return }
    guard flushTask == nil else { return }
    flushTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, !Task.isCancelled else { return }
      await self.flushPending()
    }
  }

  /// Loads the live official history once per session. It stays useful when the intranet
  /// server is unreachable, and fills the hour bili-history has not crawled yet.
  private func ensureOfficialLoaded() {
    guard officialTask == nil else { return }
    refreshOfficial()
  }

  func refreshOfficial(force: Bool = false) {
    if !force, let until = officialBlockedUntil, Date() < until { return }
    officialTask?.cancel()
    let generation = storageGeneration
    let sessionsAtRequest = sessions
    officialTask = Task { [weak self] in
      guard let self else { return }
      let fetched = await self.fetchOfficial()
      guard !Task.isCancelled, generation == self.storageGeneration else { return }
      if fetched.isEmpty {
        // Signed out or offline: do not retry on every screen for a minute.
        self.officialBlockedUntil = Date().addingTimeInterval(60)
      } else {
        self.officialBlockedUntil = nil
        // 逐条写字典会给每条记录发一次 objectWillChange：一屏卡片因此重算多次。
        // 在局部副本上合并，只有确实产出新值时才整体发布一次。
        var merged = self.records
        for (bvid, record) in fetched where sessionsAtRequest[bvid] == self.sessions[bvid] {
          let candidate = WatchHistoryMerge.choose(merged[bvid], record)
          if merged[bvid] != candidate { merged[bvid] = candidate }
        }
        if merged != self.records { self.records = merged }
      }
      self.persist()
      self.officialTask = nil
    }
  }

  func record(_ bvid: String) -> WatchRecord? { records[bvid] }
  func flushLocal() { persist(immediate: true) }
  #if DEBUG
  func debugSeed(_ records: [String: WatchRecord]) { self.records.merge(records) { _, new in new } }
  #endif

  /// Mirrors the position already being sent to Bilibili into the local cache; only the
  /// server upload depends on sync being enabled. Every heartbeat and the closing flush
  /// advance the record, so reopening resumes where the viewer actually left off. A session
  /// that already reported may not write again once a newer session took over — its late
  /// sends would drag the position back to an older moment.
  func report(_ item: WatchProgressReporter.Item, seconds: Int, sessionID: UUID = UUID()) {
    guard !item.bvid.isEmpty, seconds >= 0,
      seenSessions[item.bvid]?.contains(sessionID) != true || sessions[item.bvid] == sessionID
    else { return }
    let startedNewSession = sessions[item.bvid] != sessionID
    sessions[item.bvid] = sessionID
    seenSessions[item.bvid, default: []].insert(sessionID)
    let finished = item.duration > 0 && seconds >= item.duration
    let now = Int64(Date().timeIntervalSince1970)
    // Reuse the viewing session's timestamp from official history when it is close to now;
    // a raw device clock can be minutes off and would poison every merge by view_at.
    let viewAt = startedNewSession ? now : (records[item.bvid]?.viewAt).flatMap { existing in
      (existing > now - 7200 && existing < now + 7200) ? existing : nil
    } ?? now
    let updated = WatchRecord(bvid: item.bvid, watched: true, progress: seconds,
      duration: item.duration, finished: finished, viewAt: viewAt)
    // 心跳在同一秒可能重复上报相同进度；相同值不发布，避免整屏封面跟着重算。
    if records[item.bvid] != updated { records[item.bvid] = updated }
    requested.insert(item.bvid)
    persist()
    guard canConnect else { return }
    let body = ReportBody(bvid: item.bvid, aid: item.aid, cid: item.cid, title: item.title,
      author: item.author, authorMid: item.authorID, cover: item.cover, duration: item.duration,
      progress: seconds, viewAt: viewAt)
    outbox[item.bvid] = body
    persistOutbox()
    guard !isBlocked else { return }
    flushOutbox()
  }

  @discardableResult func testConnection() async -> String {
    guard enabled else {
      let message = "请先开启「在封面上显示观看状态」，再填写服务器地址。"
      testStatus = message
      return message
    }
    guard !addressInvalid else {
      let message = "服务器地址格式不正确，请填写完整的 http 或 https 地址。"
      testStatus = message
      return message
    }
    guard canConnect else {
      let message = "请填写服务器地址。"
      testStatus = message
      return message
    }
    do {
      let data = try await send(path: "ping", body: EmptyBody())
      let response = try JSONDecoder().decode(PingResponse.self, from: data)
      guard response.status == "success" else { throw HistoryError.api(response.message ?? "") }
      noteSuccess() // a manual probe is the user's way to end the backoff immediately
      retryTask?.cancel(); retryTask = nil
      testStatus = "连接成功。"
      await flushPending()
      flushOutbox()
    } catch {
      testStatus = "连接失败：\(error.localizedDescription)"
      // 测试失败与自动上报共用同一套退避，避免设置页反复重试把失败放大。
      noteFailure()
    }
    return testStatus ?? ""
  }

  // MARK: Network

  private struct EmptyBody: Encodable {}
  private struct ReportBody: Codable, Equatable {
    let bvid: String
    let aid: Int64
    let cid: Int64
    let title: String
    let author: String
    let authorMid: Int64
    let cover: String
    let duration: Int
    let progress: Int
    let viewAt: Int64
    enum CodingKeys: String, CodingKey {
      case bvid, aid, cid, title, author, cover, duration, progress
      case authorMid = "author_mid", viewAt = "view_at"
    }
  }
  private struct QueryResponse: Decodable {
    let status: String
    let message: String?
    let data: [String: WatchRecord]?
  }
  private struct PingResponse: Decodable {
    let status: String
    let message: String?
  }

  private func request(for path: String) throws -> URLRequest {
    guard let url = BiliHistoryConfig.endpoint(baseURL, path: path) else { throw HistoryError.badAddress }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.timeoutInterval = 3
    if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    return request
  }

  private func send<E: Encodable>(path: String, body: E) async throws -> Data {
    var request = try request(for: path)
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await transport(request)
    guard let http = response as? HTTPURLResponse else { throw HistoryError.badAddress }
    guard (200..<300).contains(http.statusCode) else { throw HistoryError.http(http.statusCode) }
    return data
  }

  private func flushPending() async {
    flushTask = nil
    let ids = Array(pending.prefix(200))
    guard !ids.isEmpty, canConnect, !isBlocked else { return }
    let generation = storageGeneration
    let sessionsAtRequest = sessions
    for id in ids { pending.remove(id); requested.remove(id) }
    guard var urlRequest = try? request(for: "query") else { failPending(ids); return }
    urlRequest.httpBody = try? JSONEncoder().encode(["bvids": ids])
    do {
      let (data, response) = try await transport(urlRequest)
      guard generation == storageGeneration else { return }
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
        failPending(ids); return
      }
      let decoded = try JSONDecoder().decode(QueryResponse.self, from: data)
      guard decoded.status == "success" else { failPending(ids); return }
      var merged = self.records
      for (bvid, record) in decoded.data ?? [:] where ids.contains(bvid)
        && sessionsAtRequest[bvid] == self.sessions[bvid] {
        let candidate = WatchHistoryMerge.choose(merged[bvid], record)
        if merged[bvid] != candidate { merged[bvid] = candidate }
      }
      if merged != self.records { self.records = merged }
      requested.formUnion(ids)
      noteSuccess(); persist()
    } catch {
      guard generation == storageGeneration else { return }
      failPending(ids)
    }
  }

  private func failPending(_ ids: [String]) {
    pending.formUnion(ids)
    noteFailure()
  }

  /// True once a server answers 404 to /report-batch: keep using the single
  /// report endpoint instead of retrying an unsupported route every heartbeat.
  private var batchReportUnavailable = false

  private func flushOutbox() {
    guard canConnect, reportTask == nil, !outbox.isEmpty, !isBlocked else { return }
    let generation = storageGeneration
    reportTask = Task { [weak self] in
      guard let self else { return }
      while generation == self.storageGeneration, !self.outbox.isEmpty {
        guard !self.isBlocked else { break }
        let batch = Array(self.outbox.prefix(self.batchReportUnavailable ? 1 : 100))
        do {
          if self.batchReportUnavailable {
            guard let entry = batch.first else { break }
            _ = try await self.send(path: "report", body: entry.value)
          } else {
            // One request for up to 100 heartbeats instead of one per video.
            let data = try await self.send(path: "report-batch", body: ["items": batch.map(\.value)])
            let response = try? JSONDecoder().decode(BatchReportResponse.self, from: data)
            guard response?.status == "success" else { self.noteFailure(); break }
          }
          guard generation == self.storageGeneration else { break }
          for entry in batch where self.outbox[entry.key] == entry.value {
            self.outbox.removeValue(forKey: entry.key)
          }
          self.persistOutbox()
          self.noteSuccess()
        } catch HistoryError.http(404) where !self.batchReportUnavailable {
          // Old bili-history has no batch endpoint; fall back to single reports.
          self.batchReportUnavailable = true
        } catch {
          guard generation == self.storageGeneration else { break }
          self.noteFailure()
          break
        }
      }
      if generation == self.storageGeneration { self.reportTask = nil }
    }
  }

  private struct BatchReportResponse: Decodable {
    let status: String
  }
}
