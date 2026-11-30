import Foundation

/// Bookmarks for the folder the user picks.
///
/// The app is not sandboxed, so the bookmark is not what grants access — the user's explicit
/// choice in the open panel does that, and it can be revisited after a relaunch. `startAccessing`
/// legitimately returns false in that configuration, which is why the result is not treated as a
/// failure: aborting on it would make the whole feature unusable.
public enum SyncBookmark {
  public static func make(for url: URL) throws -> Data {
    do {
      return try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil,
        relativeTo: nil)
    } catch {
      return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
  }

  public static func resolve(_ data: Data) throws -> URL {
    var stale = false
    if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
      bookmarkDataIsStale: &stale) {
      return url
    }
    do {
      return try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    } catch {
      throw SyncError.bookmarkUnresolvable
    }
  }

  /// Runs `body` with the folder's scope open when the system grants one, and without it when it
  /// does not. Either way the body runs exactly once.
  public static func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try body()
  }

  /// Writes and removes a probe file, so a folder that looks writable but is not (iCloud placeholder,
  /// read-only mount) is rejected before anything is committed.
  public static func probe(_ folder: URL) throws {
    try withAccess(to: folder) {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
        isDirectory.boolValue else { throw SyncError.directoryUnavailable }
      let probe = folder.appendingPathComponent(".manping-write-probe")
      do {
        try Data([0x6f, 0x6b]).write(to: probe, options: .atomic)
        let readBack = try Data(contentsOf: probe)
        try? FileManager.default.removeItem(at: probe)
        guard readBack == Data([0x6f, 0x6b]) else { throw SyncError.permissionDenied }
      } catch let error as SyncError {
        throw error
      } catch {
        throw SyncError.permissionDenied
      }
    }
  }
}
