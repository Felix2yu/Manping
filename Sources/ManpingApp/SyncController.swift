import AppKit
import Foundation
import ManpingCore
import SwiftUI

/// Keeps one file in a folder the user picked in step with this app's state.
///
/// The folder is usually inside iCloud Drive, which is what carries it to the other Macs; nothing
/// here talks to iCloud directly. Everything that can fail is a state rather than an exception:
/// sync never interrupts the user, and a failure always leaves the local data intact.
@MainActor final class SyncController: ObservableObject {
  static let shared = SyncController()

  enum State: Equatable {
    case off
    case idle
    case working
    case blocked(SyncError)
  }

  struct EnablePreview: Equatable {
    let hasRemote: Bool
    let summary: String
  }

  enum EnableMode: Equatable {
    /// Keep both sides, newest value per item wins.
    case merge
    /// Overwrite the folder with this Mac's data.
    case thisMac
    /// Replace this Mac with the folder's data.
    case otherMac
  }

  @Published private(set) var state: State = .off
  @Published private(set) var enabled = false
  @Published private(set) var folderPath: String?
  @Published private(set) var lastSyncAt: Date?
  @Published private(set) var conflicts: [SyncConflict] = []
  /// A short, non-modal line for the settings page.
  @Published private(set) var note: String?

  private let workspace: SyncWorkspace
  private var publisher: SyncPublisher?
  private var pending: Task<Void, Never>?
  private var watcher: DispatchSourceFileSystemObject?
  private var poll: Task<Void, Never>?
  private var lastPublishedDigest: String?
  /// Set while a merged document is being written into the stores, so those writes do not schedule
  /// the publish they would otherwise schedule.
  private var isApplying = false
  private weak var model: AppModel?

  private init(workspace: SyncWorkspace = .standard()) {
    self.workspace = workspace
  }

  // MARK: - 生命周期

  func attach(model: AppModel) {
    self.model = model
    hookStores()
    let meta = workspace.meta
    enabled = meta.enabled
    folderPath = meta.lastPath
    conflicts = meta.conflicts
    lastSyncAt = meta.lastSyncAt.map(Self.date(from:))
    guard meta.enabled else { state = .off; return }
    guard resolveFolder() else {
      state = .blocked(.bookmarkUnresolvable)
      note = SyncError.bookmarkUnresolvable.errorDescription
      return
    }
    state = .idle
    startWatching()
    schedule(delay: 2.5)
  }

  /// Last chance to publish before the process exits. Bounded to one second: a folder that went
  /// away or an unresponsive coordinator must not make quitting hang. A failure is harmless — the
  /// data is local and the next launch republishes it.
  func flushAndStop() {
    guard enabled, let publisher else { return }
    pending?.cancel(); pending = nil
    stopWatching()
    let tick = workspace.nextTick()
    let local = currentDocument(tick: tick, baseline: workspace.meta.baseline,
      treatDefaultsAsChosen: false)
    let workspace = self.workspace
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async {
      defer { finished.signal() }
      guard let result = try? publisher.publish(local, now: tick) else { return }
      try? workspace.update { meta in
        meta.baseline = result.document
        meta.lastSyncAt = result.document.writtenAt
      }
    }
    _ = finished.wait(timeout: .now() + 1.0)
  }

  private func hookStores() {
    model?.settingsModel.didCommit = { [weak self] in self?.schedule() }
    RecommendationFilterStore.shared.didPersist = { [weak self] in self?.schedule() }
    DanmakuFilterStore.shared.didPersist = { [weak self] in self?.schedule() }
  }

  // MARK: - 开关

  func previewEnable(at folder: URL) -> Result<EnablePreview, SyncError> {
    do {
      try SyncBookmark.probe(folder)
    } catch let error as SyncError {
      return .failure(error)
    } catch {
      return .failure(.permissionDenied)
    }
    do {
      guard let remote = try SyncTransport.read(at: folder.appendingPathComponent(SyncWorkspace.fileName))
      else { return .success(EnablePreview(hasRemote: false, summary: "")) }
      return .success(EnablePreview(hasRemote: true, summary: Self.summary(of: remote.document)))
    } catch let error as SyncError {
      return .failure(error)
    } catch {
      return .failure(.directoryUnavailable)
    }
  }

  func enable(at folder: URL, mode: EnableMode) async throws {
    let bookmark = try SyncBookmark.make(for: folder)
    try workspace.update { meta in
      meta.enabled = true
      meta.bookmark = bookmark
      meta.lastPath = folder.path
    }
    enabled = true
    folderPath = folder.path
    guard resolveFolder(), let publisher else { throw SyncError.bookmarkUnresolvable }

    // Adopting the other Mac needs no write at all: apply it, remember it as the baseline, done.
    if mode == .otherMac, let remote = try? publisher.loadRemote() {
      let plan = SyncSnapshot.plan(applying: remote.document, to: currentSnapshot())
      if !plan.isEmpty, !applyExternally(plan) { throw SyncError.applyFailed("写入失败") }
      try workspace.update { meta in
        meta.baseline = remote.document
        meta.lastSyncAt = remote.document.writtenAt
      }
      conflicts = []
      lastSyncAt = Self.date(from: remote.document.writtenAt)
      note = nil
      state = .idle
      startWatching()
      return
    }

    let tick = workspace.nextTick()
    let local = currentDocument(tick: tick, baseline: nil, treatDefaultsAsChosen: mode == .thisMac)
    let result = try await Task.detached(priority: .utility) {
      mode == .thisMac ? try publisher.replace(with: local, now: tick) : try publisher.publish(local, now: tick)
    }.value
    try finish(result)
    startWatching()
  }

  func disable(deleteRemote: Bool) {
    pending?.cancel(); pending = nil
    stopWatching()
    if deleteRemote, let publisher { try? SyncTransport.remove(at: publisher.fileURL) }
    try? workspace.update { meta in
      meta.enabled = false
      meta.bookmark = nil
      meta.lastPath = nil
      meta.baseline = nil
      meta.conflicts = []
      meta.lastSyncAt = nil
    }
    enabled = false; folderPath = nil; conflicts = []; lastSyncAt = nil
    note = nil; state = .off
    publisher = nil; lastPublishedDigest = nil
  }

  func openFolder() {
    guard let publisher else { return }
    NSWorkspace.shared.activateFileViewerSelecting([publisher.fileURL.deletingLastPathComponent()])
  }

  // MARK: - 同步

  /// Coalesces bursts: dragging a slider writes many values, publishing each one would hammer the
  /// folder. Ten seconds is the ceiling so a long drag still lands.
  func schedule(delay: TimeInterval = 3) {
    guard enabled, !isApplying else { return }
    pending?.cancel()
    pending = Task { [weak self] in
      guard let self else { return }
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      await self.syncNow()
    }
  }

  func syncNow() async {
    guard enabled, let publisher, model != nil, !isApplying else { return }
    pending?.cancel(); pending = nil
    state = .working
    let tick = workspace.nextTick()
    let local = currentDocument(tick: tick, baseline: workspace.meta.baseline,
      treatDefaultsAsChosen: false)
    do {
      let result = try await Task.detached(priority: .utility) {
        try publisher.publish(local, now: tick)
      }.value
      try finish(result)
    } catch let error as SyncError {
      state = .blocked(error)
      note = error.errorDescription
    } catch {
      state = .blocked(.applyFailed(error.localizedDescription))
    }
  }

  private func finish(_ result: SyncPublishResult) throws {
    let plan = SyncSnapshot.plan(applying: result.document, to: currentSnapshot())
    if !plan.isEmpty, !applyExternally(plan) { throw SyncError.applyFailed("写入失败") }
    lastPublishedDigest = try? SyncTransport.digest(result.document.encoded())
    try workspace.update { meta in
      meta.baseline = result.document
      meta.conflicts = Array(result.conflicts.suffix(50))
      meta.lastSyncAt = result.document.writtenAt
    }
    conflicts = Array(result.conflicts.suffix(50))
    lastSyncAt = Self.date(from: result.document.writtenAt)
    note = result.conflicts.isEmpty ? nil : "本次合并有 \(result.conflicts.count) 项冲突，较旧的值已被替换"
    state = .idle
  }

  private func applyExternally(_ plan: SyncSnapshot.Plan) -> Bool {
    isApplying = true
    defer { isApplying = false }
    return apply(plan)
  }

  private func apply(_ plan: SyncSnapshot.Plan) -> Bool {
    guard let model else { return false }
    if !plan.settings.isEmpty {
      guard let merged = MacSettings.committingBatch(plan.settings,
        capabilities: model.settingsModel.capabilities, to: PerformanceEnvironment.defaults)
      else { return false }
      model.settingsModel.applyExternal(merged)
    }
    if let recommendation = plan.recommendation,
      !RecommendationFilterStore.shared.replace(with: recommendation) { return false }
    if let danmaku = plan.danmaku, !DanmakuFilterStore.shared.replace(with: danmaku) { return false }
    return true
  }

  // MARK: - 状态

  private func currentSnapshot() -> SyncSnapshot.Local {
    SyncSnapshot.capture(settings: MacSettings.load(from: PerformanceEnvironment.defaults),
      recommendation: RecommendationFilterStore.shared.filter,
      danmaku: DanmakuFilterStore.shared.filter)
  }

  private func currentDocument(tick: Int64, baseline: SyncDocument?,
    treatDefaultsAsChosen: Bool) -> SyncDocument {
    SyncSnapshot.document(from: currentSnapshot(), baseline: baseline, tick: tick,
      writer: workspace.meta.deviceID, appVariant: appVariant,
      treatDefaultsAsChosen: treatDefaultsAsChosen)
  }

  private var appVariant: String {
    AppIdentity.variant(for: Bundle.main.bundleIdentifier) ?? ""
  }

  private static func date(from milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  static func summary(of document: SyncDocument) -> String {
    let settings = document.settings.count
    let rules = document.activeRecommendationRules.count
    let danmaku = document.activeDanmakuRules.count
    let when = date(from: document.writtenAt).formatted(date: .abbreviated, time: .shortened)
    return "\(settings) 项设置、\(rules) 条推荐规则、\(danmaku) 条弹幕规则；最近写入 \(when)。"
  }

  // MARK: - 文件夹

  @discardableResult
  private func resolveFolder() -> Bool {
    guard let data = workspace.meta.bookmark, let url = try? SyncBookmark.resolve(data) else {
      publisher = nil
      return false
    }
    publisher = SyncPublisher(fileURL: url.appendingPathComponent(SyncWorkspace.fileName))
    folderPath = url.path
    return true
  }

  private func startWatching() {
    stopWatching()
    guard let publisher else { return }
    let folder = publisher.fileURL.deletingLastPathComponent()
    let descriptor = open(folder.path, O_EVTONLY)
    if descriptor >= 0 {
      // Watch the directory, not the file: our writes replace it, and the inode changes with it.
      let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
        eventMask: [.write, .rename, .delete], queue: .main)
      source.setEventHandler { [weak self] in self?.externalChange() }
      source.setCancelHandler { close(descriptor) }
      source.resume()
      watcher = source
    }
    // Only watching the directory misses changes iCloud applies while the app is asleep, so a slow
    // poll backs it up; it costs one stat per minute.
    poll = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        guard !Task.isCancelled else { return }
        self?.externalChange()
      }
    }
  }

  private func stopWatching() {
    watcher?.cancel(); watcher = nil
    poll?.cancel(); poll = nil
  }

  /// A change from outside this app. Our own writes land here too, so the digest of what we last
  /// wrote is checked first — without it every publish would trigger the next one.
  private func externalChange() {
    guard enabled, let publisher else { return }
    if let current = try? publisher.loadRemote(),
      SyncTransport.digest(current.data) == lastPublishedDigest { return }
    schedule(delay: 1)
  }
}
