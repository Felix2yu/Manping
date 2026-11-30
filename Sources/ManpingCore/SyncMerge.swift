import Foundation

/// A place where both sides really disagreed: same item, same timestamp, different content. The
/// loser is recorded so the settings page can explain what was overwritten.
public struct SyncConflict: Codable, Equatable, Sendable {
  public enum Section: String, Codable, Sendable {
    case settings, recommendationRules, hiddenVideos, danmakuSource, danmakuFlags, danmakuRules
  }

  public let section: Section
  public let identity: String
  /// Canonical JSON of what was kept and what it replaced.
  public let kept: String
  public let replaced: String
  public let at: Int64

  public init(section: Section, identity: String, kept: String, replaced: String, at: Int64) {
    self.section = section
    self.identity = identity
    self.kept = kept
    self.replaced = replaced
    self.at = at
  }
}

/// Last-writer-wins per item, union for lists, tombstones for deletions.
///
/// Ties are broken on the payload, never on the device id: two devices merging the same pair must
/// reach the same bytes, otherwise they would keep rewriting the file at each other.
public enum SyncMerge {
  public static let maximumRecommendationRules = 2_000
  public static let maximumHiddenVideos = 2_000
  public static let maximumConflicts = 200

  public static func merge(local: SyncDocument, remote: SyncDocument, now: Int64) -> (
    document: SyncDocument, conflicts: [SyncConflict]
  ) {
    var conflicts: [SyncConflict] = []

    var document = SyncDocument(revision: max(local.revision, remote.revision) + 1, writtenAt: now,
      writer: local.writer, appVariant: local.appVariant)

    document.settings = mergeSettings(local.settings, remote.settings, now: now, into: &conflicts)
    document.recommendationRules = capped(mergeEntries(local.recommendationRules, remote.recommendationRules,
      identity: SyncSnapshot.Identity.recommendationRule, section: .recommendationRules, now: now,
      into: &conflicts), limit: maximumRecommendationRules)
    document.hiddenVideos = capped(mergeEntries(local.hiddenVideos, remote.hiddenVideos,
      identity: SyncSnapshot.Identity.hiddenVideo, section: .hiddenVideos, now: now, into: &conflicts),
      limit: maximumHiddenVideos)
    document.danmakuRules = cappedDanmakuRules(mergeEntries(local.danmakuRules, remote.danmakuRules,
      identity: SyncSnapshot.Identity.danmakuRule, section: .danmakuRules, now: now, into: &conflicts))
    document.danmakuSource = pickEntry(local.danmakuSource, remote.danmakuSource,
      identity: "source", section: .danmakuSource, now: now, into: &conflicts)
    document.danmakuFlags = mergeFlags(local.danmakuFlags, remote.danmakuFlags, now: now, into: &conflicts)

    conflicts.sort { $0.identity < $1.identity }
    if conflicts.count > maximumConflicts {
      conflicts = Array(conflicts.suffix(maximumConflicts))
    }
    return (document.normalized(), conflicts)
  }

  // MARK: - 设置

  private static func mergeSettings(_ local: [String: SyncSettingEntry],
    _ remote: [String: SyncSettingEntry], now: Int64,
    into conflicts: inout [SyncConflict]) -> [String: SyncSettingEntry] {
    var merged: [String: SyncSettingEntry] = [:]
    for rawKey in Set(local.keys).union(remote.keys) {
      // A key this build no longer syncs is copied through untouched rather than dropped, so a
      // newer device's setting survives a round trip through an older one.
      switch (local[rawKey], remote[rawKey]) {
      case (let mine?, nil): merged[rawKey] = mine
      case (nil, let theirs?): merged[rawKey] = theirs
      case (let mine?, let theirs?):
        if mine.updatedAt != theirs.updatedAt {
          merged[rawKey] = mine.updatedAt > theirs.updatedAt ? mine : theirs
        } else if mine.value == theirs.value {
          merged[rawKey] = mine
        } else {
          let winner = mine.canonicalPayload >= theirs.canonicalPayload ? mine : theirs
          let loser = winner == mine ? theirs : mine
          conflicts.append(SyncConflict(section: .settings, identity: rawKey,
            kept: winner.canonicalPayload, replaced: loser.canonicalPayload, at: now))
          merged[rawKey] = winner
        }
      case (nil, nil): break
      }
    }
    return merged
  }

  // MARK: - 列表

  private static func mergeEntries<Payload: Codable & Equatable & Sendable>(
    _ local: [SyncEntry<Payload>], _ remote: [SyncEntry<Payload>], identity: (Payload) -> String,
    section: SyncConflict.Section, now: Int64,
    into conflicts: inout [SyncConflict]) -> [SyncEntry<Payload>] {
    var mine: [String: SyncEntry<Payload>] = [:]
    var theirs: [String: SyncEntry<Payload>] = [:]
    // A file can carry duplicates if an older build merged by UUID; keep the newest per identity.
    for entry in local {
      let key = identity(entry.payload)
      if let existing = mine[key], existing.updatedAt > entry.updatedAt { continue }
      mine[key] = entry
    }
    for entry in remote {
      let key = identity(entry.payload)
      if let existing = theirs[key], existing.updatedAt > entry.updatedAt { continue }
      theirs[key] = entry
    }

    var merged: [SyncEntry<Payload>] = []
    for key in Set(mine.keys).union(theirs.keys) {
      switch (mine[key], theirs[key]) {
      case (let only?, nil): merged.append(only)
      case (nil, let only?): merged.append(only)
      case (let left?, let right?):
        merged.append(pickEntry(left, right, identity: key, section: section, now: now, into: &conflicts))
      case (nil, nil): break
      }
    }
    return prune(merged, now: now)
  }

  private static func pickEntry<Payload: Codable & Equatable & Sendable>(_ left: SyncEntry<Payload>,
    _ right: SyncEntry<Payload>, identity: String, section: SyncConflict.Section, now: Int64,
    into conflicts: inout [SyncConflict]) -> SyncEntry<Payload> {
    if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt ? left : right }
    // Same instant: a deletion wins, so a rule can never come back by accident.
    if left.deleted != right.deleted { return left.deleted ? left : right }
    if left.payload == right.payload { return left }
    let winner = left.canonicalPayload >= right.canonicalPayload ? left : right
    let loser = winner == left ? right : left
    conflicts.append(SyncConflict(section: section, identity: identity,
      kept: winner.canonicalPayload, replaced: loser.canonicalPayload, at: now))
    return winner
  }

  /// Tombstones are kept for a bounded time and a bounded count; everything older is dropped so
  /// the file does not grow forever.
  private static func prune<Payload: Codable & Equatable & Sendable>(_ entries: [SyncEntry<Payload>],
    now: Int64) -> [SyncEntry<Payload>] {
    let cutoff = now - Int64(SyncDocument.tombstoneLifetime * 1000)
    let live = entries.filter { !$0.deleted }
    var tombstones = entries.filter { $0.deleted && $0.updatedAt >= cutoff }
    tombstones.sort { $0.updatedAt > $1.updatedAt }
    return live + Array(tombstones.prefix(SyncDocument.maximumTombstones))
  }

  private static func capped<Payload: Codable & Equatable & Sendable>(_ entries: [SyncEntry<Payload>],
    limit: Int) -> [SyncEntry<Payload>] {
    let live = entries.filter { !$0.deleted }
    guard live.count > limit else { return entries }
    let kept = Set(live.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit).map(\.canonicalPayload))
    return entries.filter { $0.deleted || kept.contains($0.canonicalPayload) }
  }

  private static func cappedDanmakuRules(_ entries: [SyncEntry<DanmakuShieldRule>]) -> [SyncEntry<DanmakuShieldRule>] {
    var result: [SyncEntry<DanmakuShieldRule>] = []
    for kind in DanmakuShieldRuleKind.allCases {
      let ofKind = entries.filter { $0.payload.kind == kind }
      result += capped(ofKind, limit: DanmakuShieldLimits.cap(for: kind))
    }
    return result
  }

  // MARK: - 弹幕开关

  private static func mergeFlags(_ local: SyncDanmakuFlags, _ remote: SyncDanmakuFlags, now: Int64,
    into conflicts: inout [SyncConflict]) -> SyncDanmakuFlags {
    func pick(_ name: String, _ left: SyncBoolEntry, _ right: SyncBoolEntry) -> SyncBoolEntry {
      if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt ? left : right }
      if left.value == right.value { return left }
      conflicts.append(SyncConflict(section: .danmakuFlags, identity: name,
        kept: "\(left.value)", replaced: "\(right.value)", at: now))
      return left.value ? left : right
    }
    func pick(_ name: String, _ left: SyncNumberEntry, _ right: SyncNumberEntry) -> SyncNumberEntry {
      if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt ? left : right }
      if left.value == right.value { return left }
      conflicts.append(SyncConflict(section: .danmakuFlags, identity: name,
        kept: "\(left.value)", replaced: "\(right.value)", at: now))
      return left.value >= right.value ? left : right
    }
    return SyncDanmakuFlags(
      hideScrolling: pick("hideScrolling", local.hideScrolling, remote.hideScrolling),
      hideTop: pick("hideTop", local.hideTop, remote.hideTop),
      hideBottom: pick("hideBottom", local.hideBottom, remote.hideBottom),
      hideColored: pick("hideColored", local.hideColored, remote.hideColored),
      level: pick("level", local.level, remote.level))
  }
}

extension SyncSettingEntry {
  var canonicalPayload: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(value) else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
}
