import Foundation

/// The wire contract of bili-history's 待看冷库 channel (`/api/watchlater/backlog/*`,
/// implemented in `internal/routers/watchlater_backlog.go`). The server keeps the
/// official 稍后再看 list at 980/900 watermarks and sinks everything beyond it into
/// a local ledger with no size limit, so this channel is the only place where the
/// whole backlog exists. Mutations are executed by the server against the account
/// it is logged into; 满屏 never talks to `toview/add` for this feature.
public struct ViewLaterBacklogItem: Decodable, Identifiable, Equatable, Sendable {
  public let bvid: String
  public let aid: Int64
  public let title: String
  public let pic: String
  public let desc: String
  public let duration: Int
  public let tid: Int
  public let tname: String
  public let ownerMID: Int64
  public let ownerName: String
  public let ownerFace: String
  public let pubdate: Int64
  public let firstAddAt: Int64
  public let lastAddAt: Int64
  public let lastSeenAt: Int64
  /// One of `ViewLaterBacklogState`. Kept as the raw string so a state added by a
  /// newer server shows up as its own name instead of failing the whole page.
  public var stateRaw: String
  public let stateReason: String
  public var pinned: Bool
  public var priority: Int
  public var tags: String
  public var note: String
  public let progress: Int
  public let progressAt: Int64
  public let finished: Bool
  public let restoreCount: Int
  public let evictCount: Int
  public let evictedAt: Int64
  public let restoredAt: Int64
  public let consumedAt: Int64
  public let updatedAt: Int64
  public let link: String

  public var id: String { bvid }
  public var state: ViewLaterBacklogState? { ViewLaterBacklogState(rawValue: stateRaw) }
  /// The badge text; an unknown state falls back to the server's own word rather
  /// than an invented one.
  public var stateTitle: String {
    state?.title ?? (stateRaw.isEmpty ? "未知" : stateRaw)
  }
  /// When it entered the backlog: the official add time when Bilibili reported one,
  /// otherwise the first time the server saw it in a snapshot.
  public var addedAt: Int64 { lastAddAt > 0 ? lastAddAt : firstAddAt }
  /// Fraction drawn under the cover; a finished play fills the bar.
  public var fraction: Double {
    if finished { return 1 }
    guard duration > 0, progress > 0 else { return 0 }
    return min(1, Double(progress) / Double(duration))
  }
  /// A video 满屏 can open by bvid. The ledger only ever stores ordinary videos,
  /// but a dead row (unavailable) has nothing to play.
  public var isPlayable: Bool { !bvid.isEmpty && state != .unavailable }
  public var inHotList: Bool { state == .hot }
  public var isPinned: Bool { pinned }

  public var video: Video {
    Video(
      bvid: bvid, title: title, cover: URL(string: pic), author: ownerName,
      duration: duration, description: desc.isEmpty ? nil : desc,
      aid: aid > 0 ? aid : nil, authorID: ownerMID > 0 ? ownerMID : nil,
      avatar: URL(string: ownerFace), publishedAt: pubdate > 0 ? pubdate : nil,
      partitionID: tid > 0 ? tid : nil, partitionName: tname.isEmpty ? nil : tname)
  }

  enum CodingKeys: String, CodingKey {
    case bvid, aid, title, pic, desc, duration, tid, tname, pinned, priority, tags, note, progress, finished, link
    case ownerMID = "owner_mid"
    case ownerName = "owner_name"
    case ownerFace = "owner_face"
    case pubdate
    case firstAddAt = "first_add_at"
    case lastAddAt = "last_add_at"
    case lastSeenAt = "last_seen_at"
    case stateRaw = "state"
    case stateReason = "state_reason"
    case progressAt = "progress_at"
    case restoreCount = "restore_count"
    case evictCount = "evict_count"
    case evictedAt = "evicted_at"
    case restoredAt = "restored_at"
    case consumedAt = "consumed_at"
    case updatedAt = "updated_at"
  }
}

/// Where a ledger row currently lives. `hot` is inside the official 1000-item list,
/// `cold` is only in the local ledger, and the remaining states are terminal until
/// the user restores the video.
public enum ViewLaterBacklogState: String, CaseIterable, Identifiable, Sendable {
  case hot
  case cold
  case consumed
  case dropped
  case unavailable
  case removedExternal = "removed_external"

  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .hot: "热区"
    case .cold: "冷库"
    case .consumed: "已看完"
    case .dropped: "已移除"
    case .unavailable: "已失效"
    case .removedExternal: "外部移除"
    }
  }
}

/// The state chips above the list. `all` sends no `state` parameter at all.
public enum ViewLaterBacklogFilter: String, CaseIterable, Identifiable, Sendable {
  case all
  case hot
  case cold
  case consumed
  case unavailable
  case dropped

  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .all: "全部"
    case .hot: "热区"
    case .cold: "冷库"
    case .consumed: "已看完"
    case .unavailable: "已失效"
    case .dropped: "已移除"
    }
  }
  /// `nil` means "no state parameter".
  public var state: ViewLaterBacklogState? {
    switch self {
    case .all: nil
    case .hot: .hot
    case .cold: .cold
    case .consumed: .consumed
    case .unavailable: .unavailable
    case .dropped: .dropped
    }
  }
}

/// Sort orders the ledger accepts (`ledgerSortColumns`). Each case is one pull-down
/// entry rather than a column plus a direction toggle: a menu that reads "最近加入"
/// explains itself, "last_add_at ↑" does not.
public enum ViewLaterBacklogSort: String, CaseIterable, Identifiable, Sendable {
  case recentlyAdded
  case oldestFirst
  case longestFirst
  case shortestFirst
  case keepFirst
  case title

  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .recentlyAdded: "最近加入"
    case .oldestFirst: "最早加入"
    case .longestFirst: "时长从长到短"
    case .shortestFirst: "时长从短到长"
    case .keepFirst: "优先级从高到低"
    case .title: "标题"
    }
  }
  /// The pair the ledger understands; `sort` falls back to `last_add_at` server-side
  /// when a column is unknown, so only these names may be sent.
  public var query: (sort: String, order: String) {
    switch self {
    case .recentlyAdded: ("last_add_at", "desc")
    case .oldestFirst: ("last_add_at", "asc")
    case .longestFirst: ("duration", "desc")
    case .shortestFirst: ("duration", "asc")
    case .keepFirst: ("priority", "desc")
    case .title: ("title", "asc")
    }
  }
}

public struct ViewLaterBacklogPage: Decodable, Equatable, Sendable {
  public let list: [ViewLaterBacklogItem]
  public let total: Int
  public let page: Int
  public let size: Int

  public init(list: [ViewLaterBacklogItem] = [], total: Int = 0, page: Int = 1, size: Int = 0) {
    self.list = list
    self.total = total
    self.page = page
    self.size = size
  }
}

/// The capacity strip: where the official list sits between the two watermarks and
/// how much the ledger holds besides it.
public struct ViewLaterBacklogStats: Decodable, Equatable, Sendable {
  /// Per-state row counts (`hot`, `cold`, `consumed`, …); a state with no rows is
  /// absent from the map.
  public let counts: [String: Int]
  public let total: Int
  public let hotCount: Int
  public let capacity: Int
  public let highWatermark: Int
  public let lowWatermark: Int
  /// `auto` rotates by itself, `semi` only reports, `observe` never touches the list.
  public let mode: String
  public let disabled: Bool
  public let pendingEvict: Int

  public init(counts: [String: Int] = [:], total: Int = 0, hotCount: Int = 0, capacity: Int = 1000,
    highWatermark: Int = 980, lowWatermark: Int = 900, mode: String = "auto", disabled: Bool = false,
    pendingEvict: Int = 0)
  {
    self.counts = counts
    self.total = total
    self.hotCount = hotCount
    self.capacity = capacity
    self.highWatermark = highWatermark
    self.lowWatermark = lowWatermark
    self.mode = mode
    self.disabled = disabled
    self.pendingEvict = pendingEvict
  }

  public func count(_ state: ViewLaterBacklogState) -> Int { counts[state.rawValue] ?? 0 }
  public var coldCount: Int { count(.cold) }
  public var consumedCount: Int { count(.consumed) }
  /// 0…1 position of the official list inside its quota.
  public var fill: Double {
    guard capacity > 0 else { return 0 }
    return min(1, max(0, Double(hotCount) / Double(capacity)))
  }
  public var highFill: Double {
    guard capacity > 0 else { return 0 }
    return min(1, max(0, Double(highWatermark) / Double(capacity)))
  }
  public var lowFill: Double {
    guard capacity > 0 else { return 0 }
    return min(1, max(0, Double(lowWatermark) / Double(capacity)))
  }
  public var modeTitle: String {
    if disabled { return "已关闭" }
    switch mode {
    case "auto": return "自动腾位"
    case "semi": return "只提示"
    case "observe": return "只观察"
    default: return mode.isEmpty ? "未设置" : mode
    }
  }

  enum CodingKeys: String, CodingKey {
    case counts, total, capacity, mode, disabled
    case hotCount = "hot_count"
    case highWatermark = "high_watermark"
    case lowWatermark = "low_watermark"
    case pendingEvict = "pending_evict"
  }
}

/// What one 补回 / 移出 / 已看完 asked for, row by row. `ok == false` rows carry the
/// server's own reason (视频已失效, 列表已满, …) so the UI never has to guess.
public struct ViewLaterBacklogItemResult: Decodable, Equatable, Sendable {
  public let bvid: String
  public let ok: Bool
  public let state: String?
  public let reason: String?
}

public struct ViewLaterBacklogMutation: Decodable, Equatable, Sendable {
  public let results: [ViewLaterBacklogItemResult]
  public let success: Int
  public let failed: Int
  /// Slots freed to make room for a 补回 (the videos pushed back into the cold pool).
  public let evicted: [String]
  public let hotCount: Int

  public init(results: [ViewLaterBacklogItemResult] = [], success: Int = 0, failed: Int = 0,
    evicted: [String] = [], hotCount: Int = 0)
  {
    self.results = results
    self.success = success
    self.failed = failed
    self.evicted = evicted
    self.hotCount = hotCount
  }

  /// The three endpoints answer with different subsets (`evicted` only exists after a
  /// 补回 that had to free a slot, `hot_count` only on the ones that change the list),
  /// and Go omits empty slices — so every field is read leniently.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    results = try container.decodeIfPresent([ViewLaterBacklogItemResult].self, forKey: .results) ?? []
    success = try container.decodeIfPresent(Int.self, forKey: .success) ?? 0
    failed = try container.decodeIfPresent(Int.self, forKey: .failed) ?? 0
    evicted = try container.decodeIfPresent([String].self, forKey: .evicted) ?? []
    hotCount = try container.decodeIfPresent(Int.self, forKey: .hotCount) ?? 0
  }

  /// The first reason worth showing; nil when every row succeeded.
  public var failureReason: String? {
    results.first { !$0.ok }.flatMap { $0.reason.flatMap { $0.isEmpty ? nil : $0 } }
  }
  public var resultByBvid: [String: ViewLaterBacklogItemResult] {
    Dictionary(results.map { ($0.bvid, $0) }, uniquingKeysWith: { first, _ in first })
  }

  enum CodingKeys: String, CodingKey {
    case results, success, failed, evicted
    case hotCount = "hot_count"
  }
}

public struct ViewLaterBacklogPin: Decodable, Equatable, Sendable {
  public let bvid: String
  public let pinned: Bool
  public let priority: Int
}

public struct ViewLaterBacklogMeta: Decodable, Equatable, Sendable {
  public let bvid: String
  public let tags: String
  public let note: String
}

/// One 库存维护 run: pull the account's official list first, then rotate it down to
/// the low watermark. `skipped` is the scheduled task's answer when the server has
/// no login cookie — it is a completed run, not a failure.
public struct ViewLaterBacklogSync: Decodable, Equatable, Sendable {
  public let skipped: Bool
  public let message: String
  public let mode: String
  public let remoteCount: Int
  public let listLen: Int
  public let total: Int
  public let complete: Bool
  public let added: Int
  public let updated: Int
  public let evicted: Int
  public let consumed: Int
  public let pendingEvict: Int
  public let warnings: [String]

  public init(skipped: Bool = false, message: String = "", mode: String = "", remoteCount: Int = 0,
    listLen: Int = 0, total: Int = 0, complete: Bool = true, added: Int = 0, updated: Int = 0,
    evicted: Int = 0, consumed: Int = 0, pendingEvict: Int = 0, warnings: [String] = [])
  {
    self.skipped = skipped
    self.message = message
    self.mode = mode
    self.remoteCount = remoteCount
    self.listLen = listLen
    self.total = total
    self.complete = complete
    self.added = added
    self.updated = updated
    self.evicted = evicted
    self.consumed = consumed
    self.pendingEvict = pendingEvict
    self.warnings = warnings
  }

  /// The one line shown above the list after a run.
  public var summary: String {
    if skipped { return message.isEmpty ? "服务器没有登录 B 站，已跳过本次维护。" : message }
    var parts = ["远端 \(remoteCount) 条"]
    if added > 0 { parts.append("新增 \(added)") }
    if consumed > 0 { parts.append("清理已看完 \(consumed)") }
    parts.append(evicted > 0 ? "腾出 \(evicted) 条" : "未超过水位")
    if !complete { parts.append("列表未读全，本次不判定缺失") }
    return parts.joined(separator: " · ")
  }

  /// Two shapes answer this endpoint: the skipped one is an ad-hoc map with only
  /// `skipped` + `message`, the real run omits optional fields. Reading every key
  /// leniently keeps both from failing the whole decode.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    skipped = try container.decodeIfPresent(Bool.self, forKey: .skipped) ?? false
    message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    mode = try container.decodeIfPresent(String.self, forKey: .mode) ?? ""
    remoteCount = try container.decodeIfPresent(Int.self, forKey: .remoteCount) ?? 0
    listLen = try container.decodeIfPresent(Int.self, forKey: .listLen) ?? 0
    total = try container.decodeIfPresent(Int.self, forKey: .total) ?? 0
    complete = try container.decodeIfPresent(Bool.self, forKey: .complete) ?? true
    added = try container.decodeIfPresent(Int.self, forKey: .added) ?? 0
    updated = try container.decodeIfPresent(Int.self, forKey: .updated) ?? 0
    evicted = try container.decodeIfPresent(Int.self, forKey: .evicted) ?? 0
    consumed = try container.decodeIfPresent(Int.self, forKey: .consumed) ?? 0
    pendingEvict = try container.decodeIfPresent(Int.self, forKey: .pendingEvict) ?? 0
    warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
  }

  enum CodingKeys: String, CodingKey {
    case skipped, message, mode, total, complete, added, updated, evicted, consumed, warnings
    case remoteCount = "remote_count"
    case listLen = "list_len"
    case pendingEvict = "pending_evict"
  }
}

public extension BiliHistoryConfig {
  /// The 冷库 endpoints share the same host as the client channel but live under
  /// `/api/watchlater/backlog`, which the web UI calls too. `path` is appended
  /// verbatim (no leading slash), an empty path reads the base itself.
  static func viewLaterBacklogEndpoint(_ base: String, path: String = "") -> URL? {
    guard let base = normalizedBaseURL(base), !base.isEmpty else { return nil }
    return URL(string: base + "/api/watchlater/backlog" + (path.isEmpty ? "" : "/" + path))
  }
}
