import Foundation

/// Which settings may travel between devices.
///
/// The list is derived from the catalog minus two explicit exclusion sets rather than written out
/// by hand, because `MacSettingsCatalog.descriptors` grows over time and a hand-written allowlist
/// silently stops covering new keys. The safety property is kept by `SyncKeyPolicyTests`, which
/// pins the number of keys and asserts that the exclusions match the catalog's path controls —
/// so adding a setting breaks a test instead of quietly uploading it.
public enum SyncKeyPolicy {
  /// Never synced, even though it is an ordinary preference: it is the address of a self-hosted
  /// history server, which exposes a private network layout and is useless on another machine.
  public static let forbiddenKeys: Set<MacSettingKey> = [.historyServer]

  /// Paths and executables. Another Mac either does not have them, or has them somewhere else, and
  /// a stale path makes the player or the downloader fail on launch. They stay per machine.
  public static let machineLocalKeys: Set<MacSettingKey> = [
    .customMpv, .customLibMpv, .diskCacheDirectory,
    .screenshotDirectory, .downloadDirectory, .bbdownPath,
  ]

  public static let syncedKeys: Set<MacSettingKey> = Set(MacSettingKey.allCases)
    .subtracting(machineLocalKeys)
    .subtracting(forbiddenKeys)

  /// The raw `UserDefaults` spelling, which is what the document stores.
  public static let syncedRawKeys: Set<String> = Set(syncedKeys.map(\.rawValue))

  public static func syncs(_ key: MacSettingKey) -> Bool { syncedKeys.contains(key) }

  public enum Verdict: Equatable, Sendable {
    case synced, machineLocal, forbidden
  }

  public static func classify(_ key: MacSettingKey) -> Verdict {
    if forbiddenKeys.contains(key) { return .forbidden }
    if machineLocalKeys.contains(key) { return .machineLocal }
    return .synced
  }
}
