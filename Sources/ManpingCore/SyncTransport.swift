import CryptoKit
import Foundation

/// Reads and writes the one synced file inside the folder the user picked.
///
/// Coordination is per file, not per directory: coordinating the folder would block Finder and
/// iCloud from doing anything else in it. Writes are only allowed on top of the exact bytes that
/// were merged, so a device that lost the race rewrites instead of clobbering.
public enum SyncTransport {
  public static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  public static func read(at url: URL) throws -> (data: Data, document: SyncDocument)? {
    var coordinatorError: NSError?
    var outcome: Result<(Data, SyncDocument)?, Error> = .success(nil)
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges,
      error: &coordinatorError) { target in
      do {
        guard FileManager.default.fileExists(atPath: target.path) else {
          outcome = .success(nil); return
        }
        let data = try Data(contentsOf: target, options: .mappedIfSafe)
        outcome = .success((data, try SyncDocument.decode(data)))
      } catch {
        outcome = .failure(error)
      }
    }
    if let coordinatorError { throw map(coordinatorError) }
    return try outcome.get()
  }

  /// Writes only if the file still hashes to `expected` (nil means "must not exist yet").
  /// Throws `SyncError.concurrentWrite` when another device changed it in the meantime.
  public static func write(_ data: Data, to url: URL, expecting expected: String?) throws {
    var coordinatorError: NSError?
    var failure: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing,
      error: &coordinatorError) { target in
      do {
        let existing = FileManager.default.fileExists(atPath: target.path)
          ? try Data(contentsOf: target, options: .mappedIfSafe) : nil
        let current = existing.map(SyncTransport.digest) ?? ""
        guard current == (expected ?? "") else { throw SyncError.concurrentWrite }
        try atomicWrite(data, to: target)
      } catch {
        failure = error
      }
    }
    if let failure { throw failure }
    if let coordinatorError { throw map(coordinatorError) }
  }

  /// Deletes the synced file. Only ever called from the explicit 「删除云端的同步文件」 action, never
  /// from turning sync off: the file may belong to another Mac that is still using it.
  public static func remove(at url: URL) throws {
    var coordinatorError: NSError?
    var failure: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting,
      error: &coordinatorError) { target in
      do {
        if FileManager.default.fileExists(atPath: target.path) {
          try FileManager.default.removeItem(at: target)
        }
      } catch {
        failure = error
      }
    }
    if let failure { throw failure }
    if let coordinatorError { throw map(coordinatorError) }
  }

  /// 0600 then rename: `Data.write(.atomic)` would inherit the umask and can land as 0644.
  private static func atomicWrite(_ data: Data, to url: URL) throws {
    let folder = url.deletingLastPathComponent()
    guard FileManager.default.isWritableFile(atPath: folder.path) else { throw SyncError.permissionDenied }
    let temporary = folder.appendingPathComponent(".\(SyncWorkspace.fileName).\(UUID().uuidString).tmp")
    guard FileManager.default.createFile(atPath: temporary.path, contents: data,
      attributes: [.posixPermissions: 0o600]) else { throw SyncError.permissionDenied }
    if rename(temporary.path, url.path) != 0 {
      unlink(temporary.path)
      throw SyncError.permissionDenied
    }
  }

  private static func map(_ error: NSError) -> SyncError {
    switch error.code {
    case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: .permissionDenied
    case NSFileNoSuchFileError, NSFileReadNoSuchFileError: .directoryUnavailable
    default: .directoryUnavailable
    }
  }
}
