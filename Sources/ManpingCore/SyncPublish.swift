import Foundation

public struct SyncPublishResult: Equatable, Sendable {
  public let document: SyncDocument
  public let conflicts: [SyncConflict]
  /// Whether a remote document already existed, which decides whether the first enable needs the
  /// "merge / this Mac / the other Mac" question.
  public let hadRemote: Bool
}

/// One publish cycle: read, merge, write, and retry when the file moved underneath us.
///
/// The local document is built once per cycle and re-merged with whatever the other device wrote,
/// so losing the race costs a retry rather than the local change.
public struct SyncPublisher: Sendable {
  public let fileURL: URL
  private static let backoff: [TimeInterval] = [0, 0.05, 0.15, 0.4]

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }

  public func loadRemote() throws -> (data: Data, document: SyncDocument)? {
    try SyncTransport.read(at: fileURL)
  }

  public func publish(_ local: SyncDocument, now: Int64) throws -> SyncPublishResult {
    try retrying {
      let remote = try SyncTransport.read(at: fileURL)
      if let remote, remote.document.appVariant != local.appVariant { throw SyncError.variantMismatch }
      let merged = remote.map { SyncMerge.merge(local: local, remote: $0.document, now: now) }
        ?? (document: local, conflicts: [])
      // Merging always bumps revision and writtenAt; without this check two devices watching the
      // folder would rewrite the file back and forth forever, and iCloud Drive would turn every
      // bounce into a conflict copy. If the payload is unchanged, adopt the remote file as-is.
      if let remote, merged.document.sameContent(as: remote.document) {
        return SyncPublishResult(document: remote.document, conflicts: merged.conflicts,
          hadRemote: true)
      }
      return try write(merged.document, over: remote, writer: local, now: now,
        conflicts: merged.conflicts)
    }
  }

  /// Writes the local document as-is, without merging: the user chose "keep this Mac" and expects
  /// the other device's extra rules to be gone, not unioned in.
  public func replace(with local: SyncDocument, now: Int64) throws -> SyncPublishResult {
    try retrying {
      let remote = try SyncTransport.read(at: fileURL)
      if let remote, remote.document.appVariant != local.appVariant { throw SyncError.variantMismatch }
      return try write(local, over: remote, writer: local, now: now, conflicts: [])
    }
  }

  private func write(_ document: SyncDocument, over remote: (data: Data, document: SyncDocument)?,
    writer: SyncDocument, now: Int64, conflicts: [SyncConflict]) throws -> SyncPublishResult {
    var next = document
    next.revision = max(writer.revision, remote?.document.revision ?? 0) + 1
    next.writtenAt = now
    next.writer = writer.writer
    next.appVariant = writer.appVariant
    let data = try next.encoded()
    try SyncTransport.write(data, to: fileURL, expecting: remote.map { SyncTransport.digest($0.data) })
    return SyncPublishResult(document: next.normalized(), conflicts: conflicts, hadRemote: remote != nil)
  }

  private func retrying(_ body: () throws -> SyncPublishResult) throws -> SyncPublishResult {
    for (attempt, delay) in Self.backoff.enumerated() {
      do {
        return try body()
      } catch let error as SyncError {
        guard error == .concurrentWrite else { throw error }
        guard attempt < Self.backoff.count - 1 else { throw SyncError.mergeRetryExhausted }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
      }
    }
    throw SyncError.mergeRetryExhausted
  }
}
