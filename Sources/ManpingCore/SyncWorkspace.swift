import Foundation

public enum SyncError: Error, Equatable, LocalizedError, Sendable {
  case notConfigured
  case bookmarkUnresolvable
  case directoryUnavailable
  case permissionDenied
  case concurrentWrite
  case mergeRetryExhausted
  case variantMismatch
  case applyFailed(String)

  public var errorDescription: String? {
    switch self {
    case .notConfigured: "同步未开启。"
    case .bookmarkUnresolvable: "无法访问同步文件夹，可能已被移动或删除。"
    case .directoryUnavailable: "同步文件夹当前不可用，可能正在由 iCloud 下载。"
    case .permissionDenied: "没有写入同步文件夹的权限。"
    case .concurrentWrite: "另一台设备刚刚写入了同步文件。"
    case .mergeRetryExhausted: "同步暂时被其他设备占用，稍后会自动重试。"
    case .variantMismatch: "该文件夹属于另一个构建变体（调试版或性能测试版），已拒绝写入。"
    case .applyFailed(let detail): "合并结果未能保存到本机：\(detail)"
    }
  }
}

/// Local bookkeeping that must not live in `UserDefaults`: writing there posts
/// `UserDefaults.didChangeNotification`, which several parts of the app listen to, and the
/// bookmark plus baseline have no business being in the preferences plist.
public struct SyncMeta: Codable, Equatable, Sendable {
  public var enabled: Bool = false
  /// Security-scoped bookmark of the folder the user picked.
  public var bookmark: Data?
  /// Kept for diagnostics and for re-selecting the folder; never used to access it.
  public var lastPath: String?
  public var deviceID: String
  /// Monotonic floor for inferred timestamps, so a wrong system clock cannot make this device's
  /// changes look older than ones it already published.
  public var clockFloor: Int64 = 0
  /// The document as last published; new timestamps are inferred by diffing against it.
  public var baseline: SyncDocument?
  public var conflicts: [SyncConflict] = []
  public var lastSyncAt: Int64?

  public init(deviceID: String) {
    self.deviceID = deviceID
  }

  private enum CodingKeys: String, CodingKey {
    case enabled, bookmark, lastPath, deviceID, clockFloor, baseline, conflicts, lastSyncAt
  }

  /// Every field is optional on read: this file is written by possibly older builds.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
    bookmark = (try? container.decodeIfPresent(Data.self, forKey: .bookmark)) ?? nil
    lastPath = (try? container.decodeIfPresent(String.self, forKey: .lastPath)) ?? nil
    deviceID = (try? container.decodeIfPresent(String.self, forKey: .deviceID)) ?? SyncWorkspace.newDeviceID()
    clockFloor = (try? container.decodeIfPresent(Int64.self, forKey: .clockFloor)) ?? 0
    baseline = (try? container.decodeIfPresent(SyncDocument.self, forKey: .baseline)) ?? nil
    conflicts = (try? container.decodeIfPresent([SyncConflict].self, forKey: .conflicts)) ?? []
    lastSyncAt = (try? container.decodeIfPresent(Int64.self, forKey: .lastSyncAt)) ?? nil
  }
}

/// The app's own copy of the sync state, under `Application Support/im.yufei.manping/Sync<variant>`.
/// Debug and performance builds get their own directory so their throwaway preferences can never
/// reach a real iCloud folder.
public final class SyncWorkspace: @unchecked Sendable {
  public let directory: URL
  private let lock = NSLock()
  private var cached: SyncMeta

  public init(directory: URL) {
    self.directory = directory
    cached = SyncWorkspace.read(directory) ?? SyncMeta(deviceID: SyncWorkspace.newDeviceID())
  }

  public static func standard(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> SyncWorkspace {
    let variant = AppIdentity.variant(for: bundleIdentifier)
    let directory = AppIdentity.applicationSupportDirectory
      .appendingPathComponent("Sync" + (variant ?? "-other"), isDirectory: true)
    return SyncWorkspace(directory: directory)
  }

  /// Name of the file inside the folder the user picked.
  public static let fileName = "Manping.sync.json"

  public var meta: SyncMeta { lock.withLock { cached } }

  public func update(_ body: (inout SyncMeta) -> Void) throws {
    try lock.withLock {
      var next = cached
      body(&next)
      try Self.write(next, to: directory)
      cached = next
    }
  }

  /// Strictly increasing milliseconds per write attempt, never behind the wall clock.
  public func nextTick() -> Int64 {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    return lock.withLock {
      let tick = max(now, cached.clockFloor + 1)
      cached.clockFloor = tick
      return tick
    }
  }

  public static func newDeviceID() -> String {
    var bytes = [UInt8](repeating: 0, count: 8)
    for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }

  // MARK: - 磁盘

  private static func url(_ directory: URL) -> URL { directory.appendingPathComponent("meta.json") }

  private static func read(_ directory: URL) -> SyncMeta? {
    guard let data = try? Data(contentsOf: url(directory)) else { return nil }
    return try? JSONDecoder().decode(SyncMeta.self, from: data)
  }

  private static func write(_ meta: SyncMeta, to directory: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(meta)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      // Contains the bookmark and the device id; a Time Machine copy of it is useless and the
      // bookmark is only meaningful next to this machine's keychain state.
      var values = URLResourceValues(); values.isExcludedFromBackup = true
      var folder = directory; try folder.setResourceValues(values)
      let temporary = directory.appendingPathComponent(".meta-\(UUID().uuidString).tmp")
      guard FileManager.default.createFile(atPath: temporary.path, contents: data,
        attributes: [.posixPermissions: 0o600]) else { throw SyncError.permissionDenied }
      if rename(temporary.path, url(directory).path) != 0 {
        unlink(temporary.path)
        throw SyncError.permissionDenied
      }
    } catch let error as SyncError {
      throw error
    } catch {
      throw SyncError.permissionDenied
    }
  }
}
