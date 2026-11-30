import Foundation

/// What the app has right now, and how it becomes a document with usable timestamps.
///
/// The stores carry no per-item timestamps, and adding them to every write path would mean
/// touching each editor. Instead the timestamps are *inferred* by comparing the current state
/// with the baseline that was last published: unchanged items keep their published time, changed
/// ones get the current tick, and items that disappeared become tombstones.
public enum SyncSnapshot {
  public struct Local: Equatable, Sendable {
    public var settings: MacSettings
    public var recommendation: RecommendationFilter
    public var danmaku: DanmakuFilter

    public init(settings: MacSettings, recommendation: RecommendationFilter, danmaku: DanmakuFilter) {
      self.settings = settings
      self.recommendation = recommendation
      self.danmaku = danmaku
    }
  }

  /// Business identity, deliberately not the stored UUID: two devices that hold "the same rule"
  /// minted different UUIDs, and merging on UUIDs would turn them into duplicates.
  public enum Identity {
    public static func recommendationRule(_ rule: RecommendationFilterRule) -> String {
      "\(rule.kind.rawValue)#\(rule.valueID)"
    }
    public static func hiddenVideo(_ video: RecommendationHiddenVideo) -> String {
      video.id
    }
    public static func danmakuRule(_ rule: DanmakuShieldRule) -> String {
      rule.identity
    }
  }

  public static func capture(settings: MacSettings, recommendation: RecommendationFilter,
    danmaku: DanmakuFilter) -> Local {
    Local(settings: settings, recommendation: recommendation, danmaku: danmaku)
  }

  // MARK: - 本地状态 → 文档

  /// `treatDefaultsAsChosen` is what "keep this Mac" needs: every value is stamped as if the user
  /// had picked it, otherwise a key still at its catalog default would lose to the other device.
  public static func document(from local: Local, baseline: SyncDocument?, tick: Int64,
    writer: String, appVariant: String, treatDefaultsAsChosen: Bool = false) -> SyncDocument {
    var document = SyncDocument(revision: (baseline?.revision ?? 0),
      writtenAt: Int64(Date().timeIntervalSince1970 * 1000), writer: writer, appVariant: appVariant)

    // Settings: per key, keep the published time when the value has not moved.
    for key in SyncKeyPolicy.syncedKeys {
      let current = local.settings[key]
      let prior = baseline?.settings[key.rawValue]
      let stamp: Int64
      if let prior {
        stamp = prior.value == current ? prior.updatedAt : tick
      } else {
        // Never published. A value still equal to the catalog default is "nobody chose this",
        // so it must not outrank a real choice made on another Mac.
        stamp = !treatDefaultsAsChosen && current == MacSettingsCatalog.descriptor(key).defaultValue ? 0 : tick
      }
      document.settings[key.rawValue] = SyncSettingEntry(value: current, updatedAt: stamp)
    }

    mergeList(local: local.recommendation.rules, baseline: baseline?.recommendationRules,
      identity: Identity.recommendationRule, tick: tick, into: &document.recommendationRules)
    mergeList(local: local.recommendation.hiddenVideos, baseline: baseline?.hiddenVideos,
      identity: Identity.hiddenVideo, tick: tick, into: &document.hiddenVideos)
    mergeList(local: local.danmaku.rules, baseline: baseline?.danmakuRules,
      identity: Identity.danmakuRule, tick: tick, into: &document.danmakuRules)

    document.danmakuSource = stampEntry(local.danmaku.source, baseline?.danmakuSource, tick: tick)
    document.danmakuFlags = stampFlags(local.danmaku, baseline?.danmakuFlags, tick: tick)
    return document
  }

  private static func mergeList<Payload: Codable & Equatable & Sendable>(local: [Payload],
    baseline: [SyncEntry<Payload>]?, identity: (Payload) -> String, tick: Int64,
    into entries: inout [SyncEntry<Payload>]) {
    var prior: [String: SyncEntry<Payload>] = [:]
    for entry in baseline ?? [] { prior[identity(entry.payload)] = entry }
    var seen = Set<String>()
    for payload in local {
      let key = identity(payload)
      guard seen.insert(key).inserted else { continue }
      if let previous = prior[key], !previous.deleted, previous.payload == payload {
        entries.append(previous)
      } else {
        entries.append(SyncEntry(payload, updatedAt: tick))
      }
    }
    // Anything the baseline had and the local state no longer does was deleted on this device.
    for (key, previous) in prior where !seen.contains(key) && !previous.deleted {
      entries.append(SyncEntry(previous.payload, updatedAt: tick, deleted: true))
    }
  }

  private static func stampEntry<Payload: Codable & Equatable & Sendable>(_ payload: Payload,
    _ prior: SyncEntry<Payload>?, tick: Int64) -> SyncEntry<Payload> {
    guard let prior, prior.payload == payload, !prior.deleted else {
      return SyncEntry(payload, updatedAt: tick)
    }
    return prior
  }

  private static func stampFlags(_ filter: DanmakuFilter, _ prior: SyncDanmakuFlags?,
    tick: Int64) -> SyncDanmakuFlags {
    func stamp(_ value: Bool, _ previous: SyncBoolEntry?) -> SyncBoolEntry {
      guard let previous, previous.value == value else { return SyncBoolEntry(value: value, updatedAt: tick) }
      return previous
    }
    func stamp(_ value: Double, _ previous: SyncNumberEntry?) -> SyncNumberEntry {
      guard let previous, previous.value == value else { return SyncNumberEntry(value: value, updatedAt: tick) }
      return previous
    }
    return SyncDanmakuFlags(
      hideScrolling: stamp(filter.hideScrolling, prior?.hideScrolling),
      hideTop: stamp(filter.hideTop, prior?.hideTop),
      hideBottom: stamp(filter.hideBottom, prior?.hideBottom),
      hideColored: stamp(filter.hideColored, prior?.hideColored),
      level: stamp(Double(filter.level), prior?.level))
  }

  // MARK: - 文档 → 本地状态

  /// The changes a merged document asks for. Empty fields mean "already the same", so applying a
  /// plan is a no-op on the device that just published.
  public struct Plan: Equatable, Sendable {
    public var settings: [MacSettingKey: MacSettingValue]
    public var recommendation: RecommendationFilter?
    public var danmaku: DanmakuFilter?

    public var isEmpty: Bool { settings.isEmpty && recommendation == nil && danmaku == nil }
  }

  public static func plan(applying document: SyncDocument, to local: Local) -> Plan {
    var settings: [MacSettingKey: MacSettingValue] = [:]
    for key in SyncKeyPolicy.syncedKeys {
      guard let entry = document.settings[key.rawValue] else { continue }
      if local.settings[key] != entry.value { settings[key] = entry.value }
    }

    var plan = Plan(settings: settings, recommendation: nil, danmaku: nil)

    let recommendation = RecommendationFilter(rules: document.activeRecommendationRules,
      hiddenVideos: document.activeHiddenVideos)
    if recommendation != local.recommendation { plan.recommendation = recommendation }

    let danmaku = DanmakuFilter(rules: document.activeDanmakuRules,
      hideScrolling: document.danmakuFlags.hideScrolling.value,
      hideTop: document.danmakuFlags.hideTop.value,
      hideBottom: document.danmakuFlags.hideBottom.value,
      hideColored: document.danmakuFlags.hideColored.value,
      level: Int(document.danmakuFlags.level.value.rounded()),
      source: document.danmakuSource.deleted ? .builtin : document.danmakuSource.payload)
    if danmaku != local.danmaku { plan.danmaku = danmaku }
    return plan
  }
}
