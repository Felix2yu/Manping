import Foundation

/// One value in the synced document, with the moment it last changed on the device that wrote it.
/// Timestamps are Unix milliseconds: merging compares them for equality, which floating point
/// cannot do reliably. `0` means "never chosen by a person", so any real timestamp wins over it
/// and a fresh install's defaults never overwrite a choice made elsewhere.
public struct SyncSettingEntry: Codable, Equatable, Sendable {
  public var value: MacSettingValue
  public var updatedAt: Int64

  public init(value: MacSettingValue, updatedAt: Int64) {
    self.value = value
    self.updatedAt = updatedAt
  }
}

public struct SyncBoolEntry: Codable, Equatable, Sendable {
  public var value: Bool
  public var updatedAt: Int64

  public init(value: Bool, updatedAt: Int64) {
    self.value = value
    self.updatedAt = updatedAt
  }
}

public struct SyncNumberEntry: Codable, Equatable, Sendable {
  public var value: Double
  public var updatedAt: Int64

  public init(value: Double, updatedAt: Int64) {
    self.value = value
    self.updatedAt = updatedAt
  }
}

/// A state plus its metadata. For lists this is also the tombstone: `deleted` marks an entry the
/// user removed, and the payload stays so the identity can still be computed. Without tombstones
/// a union merge would resurrect everything one device deleted.
public struct SyncEntry<Payload: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
  public var payload: Payload
  public var updatedAt: Int64
  public var deleted: Bool

  public init(_ payload: Payload, updatedAt: Int64, deleted: Bool = false) {
    self.payload = payload
    self.updatedAt = updatedAt
    self.deleted = deleted
  }
}

/// The shield switches that belong to the filter itself rather than to a rule, so they survive a
/// change of source and are merged field by field.
public struct SyncDanmakuFlags: Codable, Equatable, Sendable {
  public var hideScrolling: SyncBoolEntry
  public var hideTop: SyncBoolEntry
  public var hideBottom: SyncBoolEntry
  public var hideColored: SyncBoolEntry
  public var level: SyncNumberEntry

  public init(hideScrolling: SyncBoolEntry, hideTop: SyncBoolEntry, hideBottom: SyncBoolEntry,
    hideColored: SyncBoolEntry, level: SyncNumberEntry) {
    self.hideScrolling = hideScrolling
    self.hideTop = hideTop
    self.hideBottom = hideBottom
    self.hideColored = hideColored
    self.level = level
  }

  public static func zero() -> SyncDanmakuFlags {
    SyncDanmakuFlags(hideScrolling: SyncBoolEntry(value: false, updatedAt: 0),
      hideTop: SyncBoolEntry(value: false, updatedAt: 0),
      hideBottom: SyncBoolEntry(value: false, updatedAt: 0),
      hideColored: SyncBoolEntry(value: false, updatedAt: 0),
      level: SyncNumberEntry(value: 0, updatedAt: 0))
  }
}

/// Why a synced file could not be used. Every case is a user-visible state rather than a crash:
/// the app stops writing instead of overwriting something it does not understand.
public enum SyncDocumentError: Error, Equatable, LocalizedError, Sendable {
  case tooLarge
  case schemaTooNew(Int)
  case malformed(String)

  public var errorDescription: String? {
    switch self {
    case .tooLarge: "同步文件超过 4 MB 上限，未读取。"
    case .schemaTooNew(let version): "此文件由更新版本的满屏写入（版本 \(version)），本次只读不修改。"
    case .malformed(let detail): "同步文件无法解析：\(detail)"
    }
  }
}

/// Everything that travels between devices, in one file, so the three sections are committed
/// together and there is no window where settings are new but the lists are stale.
///
/// The document is deliberately not `MacSettingsBackup`: that one is a strict one-way snapshot
/// (an unknown key is an error), while syncing has to tolerate keys and fields it does not know
/// yet, otherwise one newer device would break every older one.
public struct SyncDocument: Codable, Equatable, Sendable {
  public static let schemaVersion = 1
  public static let maximumDataSize = 4 * 1024 * 1024
  /// A device offline longer than this may resurrect something deleted elsewhere; see `docs/Sync.md`.
  public static let tombstoneLifetime: TimeInterval = 180 * 24 * 3600
  public static let maximumTombstones = 1_000

  public var schemaVersion: Int
  /// Bumped on every write; used to notice that another device wrote while we were merging.
  public var revision: Int
  public var writtenAt: Int64
  /// Device identifier of the last writer. Diagnostics only, never a tie-break: ties resolve on
  /// the payload so that two devices merging the same pair always agree.
  public var writer: String
  /// `""`, `"-debug"` or `"-perf"`; a document written by another variant is refused.
  public var appVariant: String

  public var settings: [String: SyncSettingEntry]
  public var recommendationRules: [SyncEntry<RecommendationFilterRule>]
  public var hiddenVideos: [SyncEntry<RecommendationHiddenVideo>]
  /// Which shield list applies. Devices that disagree switch wholesale to the newer choice;
  /// merging rule by rule would quietly turn the exclusive choice into a union.
  public var danmakuSource: SyncEntry<DanmakuShieldSource>
  public var danmakuFlags: SyncDanmakuFlags
  public var danmakuRules: [SyncEntry<DanmakuShieldRule>]

  public init(revision: Int, writtenAt: Int64, writer: String, appVariant: String,
    settings: [String: SyncSettingEntry] = [:],
    recommendationRules: [SyncEntry<RecommendationFilterRule>] = [],
    hiddenVideos: [SyncEntry<RecommendationHiddenVideo>] = [],
    danmakuSource: SyncEntry<DanmakuShieldSource> = SyncEntry(.builtin, updatedAt: 0),
    danmakuFlags: SyncDanmakuFlags = .zero(), danmakuRules: [SyncEntry<DanmakuShieldRule>] = []) {
    self.schemaVersion = Self.schemaVersion
    self.revision = revision
    self.writtenAt = writtenAt
    self.writer = writer
    self.appVariant = appVariant
    self.settings = settings
    self.recommendationRules = recommendationRules
    self.hiddenVideos = hiddenVideos
    self.danmakuSource = danmakuSource
    self.danmakuFlags = danmakuFlags
    self.danmakuRules = danmakuRules
  }

  public static func empty(writer: String, appVariant: String, now: Int64) -> SyncDocument {
    SyncDocument(revision: 0, writtenAt: now, writer: writer, appVariant: appVariant)
  }

  // MARK: - 编解码

  private struct Header: Decodable { let schemaVersion: Int }

  /// Reads the version first, so a file from a newer build is reported as such instead of as a
  /// parse failure, and never gets overwritten.
  public static func decode(_ data: Data) throws -> SyncDocument {
    guard data.count <= maximumDataSize else { throw SyncDocumentError.tooLarge }
    let header: Header
    do {
      header = try JSONDecoder().decode(Header.self, from: data)
    } catch {
      throw SyncDocumentError.malformed("缺少 schemaVersion")
    }
    guard header.schemaVersion <= schemaVersion else { throw SyncDocumentError.schemaTooNew(header.schemaVersion) }
    do {
      return try JSONDecoder().decode(SyncDocument.self, from: data)
    } catch {
      throw SyncDocumentError.malformed(error.localizedDescription)
    }
  }

  /// Sorted keys and stable array order, so two devices merging the same pair produce identical
  /// bytes and a repeated write is a no-op.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(normalized())
    guard data.count <= Self.maximumDataSize else { throw SyncDocumentError.tooLarge }
    return data
  }

  /// Deterministic ordering for everything that came out of a set-like merge.
  public func normalized() -> SyncDocument {
    var copy = self
    copy.recommendationRules.sort { lhs, rhs in
      lhs.updatedAt == rhs.updatedAt ? lhs.payload.id.uuidString < rhs.payload.id.uuidString
        : lhs.updatedAt < rhs.updatedAt
    }
    copy.hiddenVideos.sort { lhs, rhs in
      lhs.updatedAt == rhs.updatedAt ? lhs.payload.id < rhs.payload.id : lhs.updatedAt < rhs.updatedAt
    }
    copy.danmakuRules.sort { lhs, rhs in
      lhs.updatedAt == rhs.updatedAt ? lhs.payload.id.uuidString < rhs.payload.id.uuidString
        : lhs.updatedAt < rhs.updatedAt
    }
    return copy
  }

  /// Same synced payload, ignoring the bookkeeping that changes on every write. Used to avoid
  /// rewriting the file when merging brought nothing new from either side.
  public func sameContent(as other: SyncDocument) -> Bool {
    let left = normalized()
    let right = other.normalized()
    return left.schemaVersion == right.schemaVersion && left.appVariant == right.appVariant
      && left.settings == right.settings && left.recommendationRules == right.recommendationRules
      && left.hiddenVideos == right.hiddenVideos && left.danmakuSource == right.danmakuSource
      && left.danmakuFlags == right.danmakuFlags && left.danmakuRules == right.danmakuRules
  }

  /// Active entries, i.e. what the app actually applies.
  public var activeRecommendationRules: [RecommendationFilterRule] {
    recommendationRules.filter { !$0.deleted }.map(\.payload)
  }
  public var activeHiddenVideos: [RecommendationHiddenVideo] {
    hiddenVideos.filter { !$0.deleted }.map(\.payload)
  }
  public var activeDanmakuRules: [DanmakuShieldRule] {
    danmakuRules.filter { !$0.deleted }.map(\.payload)
  }
}

extension SyncEntry {
  /// Canonical text of the payload, the deterministic tie-break when two devices wrote the same
  /// instant with different values. Using the payload rather than the device id keeps the merge
  /// commutative, so `merge(a, b) == merge(b, a)`.
  var canonicalPayload: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(payload) else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
}
