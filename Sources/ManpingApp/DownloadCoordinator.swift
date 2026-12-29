import AppKit
import Darwin
import ManpingCore
import SwiftUI

/// The download queue: saved records, running transfers and their identities. Moved out of
/// AppModel, which still decides what to download from the playing video or episode.
@MainActor final class DownloadCoordinator: ObservableObject {
  @Published var records: [DownloadRecord] = []
  private let service: BiliService
  private let store: DownloadStore?
  private let fixtures: Bool
  /// Shows a failure the way the app shows its other errors.
  private let report: (String) -> Void
  private var tasks: [String: Task<Void, Never>] = [:]
  private var identities: [String: AuthSnapshot] = [:]
  /// Bounded concurrency: at most three transfers/merge pipelines run at once, in arrival order.
  private var admission = DownloadAdmission()
  private var waitingBindings: [String: AuthSnapshot] = [:]
  private var waitingRecords: [String: DownloadRecord] = [:]

  init(service: BiliService, store: DownloadStore?, records: [DownloadRecord] = [], fixtures: Bool,
    report: @escaping (String) -> Void) {
    self.service = service; self.store = store; self.records = records; self.fixtures = fixtures; self.report = report
  }

  /// Saves and queues one task per choice, all into `directory`.
  func launch(_ choices: [(source: String, title: String, options: DownloadOptions)], directory: URL) {
    guard let store else { report("没有可下载的分集。"); return }
    var queued: [DownloadRecord] = []
    for (source, title, var choice) in choices {
      choice.directory = directory.path
      let record = DownloadRecord(bvid: source, title: title, options: choice, createdAt: Date())
      do { try store.save(record); queued.append(record) } catch { report(error.localizedDescription) }
    }
    records = (try? store.records()) ?? records
    // Bind the queue to the login that created it; a later identity change stops these tasks.
    Task { @MainActor [self] in
      let snapshot = await service.authSnapshot()
      for record in queued { enqueue(record, binding: snapshot) }
    }
  }
  var canSave: Bool { store != nil }
  /// Logout and quitting stop every transfer and release the waiting queue.
  func cancelAll() {
    for task in tasks.values { task.cancel() }
    admission = DownloadAdmission()
    waitingBindings.removeAll(); waitingRecords.removeAll()
    identities.removeAll()
  }
  /// Transfers started or queued under another login stop when the identity changes.
  func cancel(notMatching snapshot: AuthSnapshot) {
    for (id, binding) in identities where !binding.sameIdentity(as: snapshot) { tasks[id]?.cancel() }
    for (id, binding) in waitingBindings where !binding.sameIdentity(as: snapshot) {
      waitingBindings.removeValue(forKey: id)
      if let record = waitingRecords.removeValue(forKey: id) {
        markStopped(record, error: "账号已切换，等待中的任务已停止，可重新恢复。")
      }
      startWaiting(admission.remove(id))
    }
  }
  func retry(_ record: DownloadRecord) {
    guard !fixtures, !admission.contains(record.id), record.state != "complete" else { return }
    guard record.options != nil else { report("旧任务缺少分集与画质信息，请从播放页重新建立任务。"); return }
    Task { @MainActor [self] in
      let snapshot = await service.authSnapshot()
      enqueue(record, binding: snapshot)
    }
  }
  private func enqueue(_ record: DownloadRecord, binding: AuthSnapshot) {
    guard !fixtures, store != nil, !admission.contains(record.id) else { return }
    if admission.enqueue(record.id) {
      waitingBindings.removeValue(forKey: record.id)
      waitingRecords.removeValue(forKey: record.id)
      start(record, queuedUnder: binding)
    } else {
      waitingBindings[record.id] = binding
      waitingRecords[record.id] = record
    }
  }
  private func startWaiting(_ ids: [String]) {
    guard !ids.isEmpty else { return }
    Task { @MainActor [self] in
      let snapshot = await service.authSnapshot()
      for id in ids {
        guard let record = waitingRecords.removeValue(forKey: id) else {
          startWaiting(admission.remove(id))
          continue
        }
        let binding = waitingBindings.removeValue(forKey: id)
        if let binding, !binding.sameIdentity(as: snapshot) {
          markStopped(record, error: "账号已切换，等待中的任务已停止，可重新恢复。")
          startWaiting(admission.remove(id))
          continue
        }
        start(record, queuedUnder: binding ?? snapshot)
      }
    }
  }
  private func markStopped(_ record: DownloadRecord, error: String) {
    var stopped = record
    stopped.state = "cancelled"
    stopped.error = error
    try? update(stopped)
  }
  private func checkIdentity(_ snapshot: AuthSnapshot) async throws {
    try Task.checkCancellation()
    let current = await service.authSnapshot()
    try Task.checkCancellation()
    guard current.epoch == snapshot.epoch, current.identityRevision == snapshot.identityRevision else { throw CancellationError() }
  }
  private func start(_ record: DownloadRecord, queuedUnder binding: AuthSnapshot?) {
    guard let options = record.options, store != nil, tasks[record.id] == nil else { return }
    tasks[record.id] = Task { [self] in
      var current = record
      var mediaPublished = false
      let temporary = AppModel.support.appendingPathComponent("Transfers").appendingPathComponent(record.id)
      let checkpoint = AppModel.support.appendingPathComponent("Completion").appendingPathComponent(record.id + ".json")
      let snapshot: AuthSnapshot
      if let binding { snapshot = binding } else { snapshot = await service.authSnapshot() }
      identities[record.id] = snapshot
      defer {
        tasks[record.id] = nil
        identities[record.id] = nil
        waitingBindings.removeValue(forKey: record.id)
        waitingRecords.removeValue(forKey: record.id)
        startWaiting(admission.remove(record.id))
      }
      do {
        if current.state == "attachment_failed" {
          guard !current.output.isEmpty, FileManager.default.fileExists(atPath: current.output) else {
            throw BiliError.dependency("媒体文件已不存在，请重新下载视频。")
          }
          let directory = try await prepare(options.directory)
          current.state = "downloading"; current.progress = 0; current.error = ""; try update(current)
          try await exportDanmaku(cid: options.cid, directory: directory,
            stem: options.stem ?? (record.bvid + "-" + String(options.cid ?? 0)), snapshot: snapshot)
          current.state = "complete"; current.progress = 1; current.error = ""; try update(current)
          try? FileManager.default.removeItem(at: temporary)
          return
        }
        if let recovered = try await DownloadCompletion.recover(checkpoint: checkpoint) {
          current.state = "complete"; current.progress = 1; current.output = recovered.path
          current.error = "已从完成记录恢复媒体；如需要附加弹幕，请单独导出。"
          try update(current); return
        }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        do { try FileManager.default.createDirectory(at: checkpoint.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { throw DownloadFailure.disk(operation: "创建完成记录目录", code: (error as NSError).code) }
        let directory = try await prepare(options.directory)
        current.state = "downloading"; current.error = ""; try update(current)
        let video: Video
        let manifest: PlaybackManifest?
        if let episodeID = options.episodeID {
          let details = try await service.pgcDetails(PGCSelection(episodeID: episodeID), expectedIdentity: snapshot)
          guard let episode = details.episodes.first(where: { $0.id == episodeID }), episode.cid == options.cid else { throw BiliError.invalidResponse("剧集信息已改变，请重新创建任务。") }
          video = Video(bvid: episode.bvid, title: episode.title, cover: episode.cover, cid: episode.cid, aid: episode.aid)
          manifest = [.video, .audio].contains(options.content) ? try await service.pgcPlayback(episode, quality: options.quality, expectedIdentity: snapshot) : nil
        } else {
          let detail = try await service.detail(record.bvid, expectedIdentity: snapshot)
          video = Video(bvid: detail.bvid, title: detail.title, cover: detail.cover, cid: options.cid ?? detail.cid, aid: detail.aid)
          manifest = [.video, .audio].contains(options.content) ? try await service.playback(video, quality: options.quality, expectedIdentity: snapshot) : nil
        }
        try await checkIdentity(snapshot)
        let stem = options.stem ?? (record.bvid + "-" + String(options.cid ?? 0))
        var output = directory.appendingPathComponent(stem + ".mp4")
        switch options.content {
        case .video:
          guard let manifest else { throw BiliError.invalidResponse("没有播放地址") }
          let codec: PlaybackCodec = options.codec == .avc ? .h264 : options.codec == .hevc ? .hevc : .av1
          let preferences = PlaybackPreferences(codec: codec, quality: options.quality)
          let choice = try PlaybackSelector.select(manifest, preferences: preferences, supportsHardware: { _ in true })
          _ = try await DownloadCompletion.checkDestination(output)
          let gate = DownloadProgressGate()
          let vFile = try await DownloadWorker.resumeTransfer(request: service.mediaRequest(choice.videoURL), to: temporary.appendingPathComponent("video.m4s"), identity: "aid:\(video.aid ?? 0):cid:\(video.cid ?? 0):video:\(choice.video.quality):codec:\(choice.video.codecID):bw:\(choice.video.bandwidth)") { progress in
            guard gate.admits(progress) else { return }
            Task { @MainActor in self.updateProgress(record.id, progress * 0.8) }
          }
          try await checkIdentity(snapshot)
          let aFile = try await DownloadWorker.resumeTransfer(request: service.mediaRequest(choice.audioURL), to: temporary.appendingPathComponent("audio.m4s"), identity: "aid:\(video.aid ?? 0):cid:\(video.cid ?? 0):audio:\(choice.audio.quality):codec:\(choice.audio.codecID):bw:\(choice.audio.bandwidth)") { progress in
            guard gate.admits(progress) else { return }
            Task { @MainActor in self.updateProgress(record.id, 0.8 + progress * 0.15) }
          }
          try await checkIdentity(snapshot); current.state = "merging"; current.progress = 0.95; try update(current)
          let staged = temporary.appendingPathComponent("output.mp4")
          if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
          try await DownloadWorker.merge(video: vFile, audio: aFile, output: staged, ffmpeg: AppModel.ffmpeg)
          try await checkIdentity(snapshot)
          output = try await DownloadCompletion.publish(staged: staged, to: output, checkpoint: checkpoint)
          mediaPublished = true
        case .audio:
          guard let audio = manifest?.audio.first else { throw BiliError.invalidResponse("没有可下载的音频。") }
          output = directory.appendingPathComponent(stem + ".m4a")
          _ = try await DownloadCompletion.checkDestination(output)
          let gate = DownloadProgressGate()
          let file = try await DownloadWorker.resumeTransfer(request: service.mediaRequest(audio.url), to: temporary.appendingPathComponent("audio.m4a"), identity: "aid:\(video.aid ?? 0):cid:\(video.cid ?? 0):audio:\(audio.quality):codec:\(audio.codecID):bw:\(audio.bandwidth)") { progress in
            guard gate.admits(progress) else { return }
            Task { @MainActor in self.updateProgress(record.id, progress) }
          }
          try await checkIdentity(snapshot)
          output = try await DownloadCompletion.publish(staged: file, to: output, checkpoint: checkpoint)
          mediaPublished = true
        case .cover:
          guard let cover = video.cover else { throw BiliError.invalidResponse("没有可下载的封面。") }
          output = directory.appendingPathComponent(stem + "." + (["png", "jpeg", "jpg", "webp", "avif"].contains(cover.pathExtension.lowercased()) ? cover.pathExtension.lowercased() : "jpg"))
          _ = try await DownloadCompletion.checkDestination(output)
          let file = try await DownloadWorker.resumeTransfer(request: service.mediaRequest(ImageCache.secured(cover)), to: temporary.appendingPathComponent("cover"))
          try await checkIdentity(snapshot)
          output = try await DownloadCompletion.publish(staged: file, to: output, checkpoint: checkpoint)
          mediaPublished = true
        case .danmaku:
          guard let cid = video.cid else { throw BiliError.invalidResponse("没有弹幕标识") }
          output = directory.appendingPathComponent(stem + ".xml")
          _ = try await DownloadCompletion.checkDestination(output)
          let xml = try await service.exportDanmakuXML(cid: cid, expectedIdentity: snapshot)
          let staged = temporary.appendingPathComponent("danmaku.xml")
          try xml.write(to: staged, options: .atomic)
          try await checkIdentity(snapshot)
          output = try await DownloadCompletion.publish(staged: staged, to: output, checkpoint: checkpoint)
          mediaPublished = true
        case .subtitle:
          guard let aid = video.aid, let cid = video.cid else { throw BiliError.invalidResponse("没有字幕媒体标识") }
          let tracks = DownloadSubtitleTrack.filtered(try await service.downloadSubtitleTracks(aid: aid, cid: cid, expectedIdentity: snapshot), filterAI: options.filterAISubtitle)
          guard let track = tracks.first(where: { $0.id == options.subtitleID }) ?? tracks.first(where: { $0.language == options.subtitleLanguage }) else {
            throw BiliError.invalidResponse("所选字幕已不可用，请重新选择字幕。")
          }
          let language = track.language.range(of: "^[A-Za-z0-9-]{1,32}$", options: .regularExpression) != nil ? track.language : "subtitle"
          output = directory.appendingPathComponent(stem + "-" + language + ".srt")
          _ = try await DownloadCompletion.checkDestination(output)
          let cues = try await service.downloadSubtitleCues(track: track, expectedIdentity: snapshot)
          let staged = temporary.appendingPathComponent("subtitle.srt")
          try DownloadExport.subtitleSRT(cues).write(to: staged, options: .atomic)
          try await checkIdentity(snapshot)
          output = try await DownloadCompletion.publish(staged: staged, to: output, checkpoint: checkpoint)
          mediaPublished = true
        }
        current.output = output.path
        if options.content == .video, options.includeDanmaku, let cid = video.cid {
          try await exportDanmaku(cid: cid, directory: directory,
            stem: options.stem ?? (record.bvid + "-" + String(options.cid ?? 0)), snapshot: snapshot)
        }
        current.state = "complete"; current.progress = 1; current.output = output.path; try update(current)
        try? FileManager.default.removeItem(at: temporary)
        if FileManager.default.fileExists(atPath: output.path), MacSettings.load(from: PerformanceEnvironment.defaults).bool(.openDownloadFolder) { NSWorkspace.shared.activateFileViewerSelecting([output]) }
      } catch {
        current.state = mediaPublished ? "attachment_failed" : Task.isCancelled || error is CancellationError ? "cancelled" : "failed"
        if mediaPublished { current.progress = 1 }
        current.error = mediaPublished ? "媒体已保存；附加弹幕导出或任务记录失败：" + error.localizedDescription : error.localizedDescription
        do { try update(current) } catch {
          if let index = records.firstIndex(where: { $0.id == current.id }) { records[index] = current }
          report("任务记录写入失败；恢复下载时会校验持久完成记录。")
        }
      }
    }
  }
  private func prepare(_ directory: String) async throws -> URL {
    if directory.isEmpty { return AppModel.support }
    return try await DownloadCompletion.prepareDirectory(URL(fileURLWithPath: directory))
  }
  private func exportDanmaku(cid: Int64?, directory: URL, stem: String, snapshot: AuthSnapshot) async throws {
    guard let cid else { throw BiliError.invalidResponse("没有弹幕标识") }
    let xml = try await service.exportDanmakuXML(cid: cid, expectedIdentity: snapshot)
    try await checkIdentity(snapshot)
    let destination = directory.appendingPathComponent(stem + ".xml")
    if !FileManager.default.fileExists(atPath: destination.path) {
      try DownloadExport.write(xml, to: destination)
    }
  }
  private func update(_ record: DownloadRecord) throws {
    var value = record
    // 完成时间只写一次：重试或补弹幕再次完成时不覆盖首次完成时刻。
    if value.state == "complete", value.completedAt == nil { value.completedAt = Date() }
    try store?.save(value)
    records = try store?.records() ?? []
  }
  /// Progress callbacks arrive per network packet; publish at most every half percent so a
  /// running download does not re-render the whole app (and close menus) hundreds of times a second.
  private func updateProgress(_ id: String, _ progress: Double) {
    if let index = records.firstIndex(where: { $0.id == id && $0.state == "downloading" }),
      progress - records[index].progress >= 0.005 || progress >= 1 {
      records[index].progress = progress
    }
  }
  private static func isActive(_ state: String) -> Bool {
    ["queued", "downloading", "merging"].contains(state)
  }
  var hasFinishedRecords: Bool { records.contains { !Self.isActive($0.state) } }
  /// 只删任务记录，磁盘上已下载的文件保持不动。
  func delete(_ record: DownloadRecord) {
    guard !Self.isActive(record.state) else { return }
    tasks[record.id]?.cancel(); tasks[record.id] = nil
    if let store {
      do { try store.delete(id: record.id) } catch { report(error.localizedDescription); return }
    }
    records.removeAll { $0.id == record.id }
  }
  /// 清空所有已结束的记录；进行中的任务不受影响。
  func clearFinished() {
    for record in records where !Self.isActive(record.state) {
      tasks[record.id]?.cancel(); tasks[record.id] = nil
      if let store {
        do { try store.delete(id: record.id) } catch { report(error.localizedDescription); return }
      }
      records.removeAll { $0.id == record.id }
    }
  }
  func cancel(_ id: String) {
    // A waiting task has no transfer yet; cancel it immediately and free its slot.
    if waitingRecords.removeValue(forKey: id) != nil {
      waitingBindings.removeValue(forKey: id)
      startWaiting(admission.remove(id))
      if var stopped = records.first(where: { $0.id == id }) {
        stopped.state = "cancelled"; stopped.error = "已取消等待中的任务。"
        try? update(stopped)
      }
      return
    }
    // Cancelling keeps the partial transfer and its sidecar so a later retry can resume.
    tasks[id]?.cancel()
  }
  /// Only an explicit confirmation clears a stopped task's internal partial data.
  /// A disconnected destination volume keeps the row and its temporary files for a later attempt.
  func removeStopped(_ id: String) async {
    guard !fixtures, !admission.contains(id), let store,
      let record = records.first(where: { $0.id == id }),
      ["cancelled", "failed", "interrupted"].contains(record.state)
    else { return }
    let ready = await canCheckRemovalFolders(for: record)
    guard !Task.isCancelled, !admission.contains(id),
      let current = records.first(where: { $0.id == id }),
      current.state == record.state, current.options == record.options, current.output == record.output
    else { return }
    guard ready else {
      report("无法核对保存位置，任务和临时文件已保留。请连接存储设备或恢复原目录后再移除。")
      return
    }
    do { try store.delete(id: id) } catch { report(error.localizedDescription); return }
    records.removeAll { $0.id == id }
    await discardTransfers(for: record)
  }
  private func canCheckRemovalFolders(for record: DownloadRecord) async -> Bool {
    guard UUID(uuidString: record.id)?.uuidString == record.id, let options = record.options else {
      return true  // Legacy records have no managed paths to discard.
    }
    let support = AppModel.support
    return await Task.detached(priority: .utility) {
      let task = support.appendingPathComponent("Transfers/\(record.id)")
      let checkpoint = support.appendingPathComponent("Completion/\(record.id).json")
      func absent(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) != 0 && errno == ENOENT
      }
      // An early conflict can leave just a database row. Removing it needs no external volume.
      if absent(task) && absent(checkpoint) { return true }
      var paths = [options.directory]
      if !record.output.isEmpty {
        paths.append(URL(fileURLWithPath: record.output).deletingLastPathComponent().path)
      }
      return Set(paths).allSatisfy { path in
        var info = stat()
        return path.hasPrefix("/") && fstatat(AT_FDCWD, path, &info, 0) == 0
          && info.st_mode & S_IFMT == S_IFDIR
      }
    }.value
  }
  /// Clean only this task's private staging files and sidecars. Published outputs are never touched,
  /// including when the chosen download directory is an alias inside the support directory.
  private func discardTransfers(for record: DownloadRecord) async {
    guard UUID(uuidString: record.id)?.uuidString == record.id, let options = record.options else { return }
    let support = AppModel.support
    let directory = options.directory
    let output = record.output
    await Task.detached(priority: .utility) {
      let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
      let root = open(support.path, flags)
      guard root >= 0 else { return }
      defer { close(root) }
      var protected = [directory]
      if !output.isEmpty { protected.append(URL(fileURLWithPath: output).deletingLastPathComponent().path) }
      func privateFolder(_ fd: Int32) -> stat? {
        var folder = stat()
        guard fstat(fd, &folder) == 0 else { return nil }
        for path in Set(protected) {
          var info = stat()
          guard path.hasPrefix("/"), fstatat(AT_FDCWD, path, &info, 0) == 0,
            info.st_dev != folder.st_dev || info.st_ino != folder.st_ino
          else { return nil }
        }
        return folder
      }
      func unlinkRegular(_ folder: Int32, _ name: String) {
        var file = stat()
        guard fstatat(folder, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
          file.st_mode & S_IFMT == S_IFREG
        else { return }
        _ = unlinkat(folder, name, 0)
      }
      let completion = openat(root, "Completion", flags)
      if completion >= 0 {
        defer { close(completion) }
        if privateFolder(completion) != nil { unlinkRegular(completion, record.id + ".json") }
      }
      let transfers = openat(root, "Transfers", flags)
      guard transfers >= 0 else { return }
      defer { close(transfers) }
      let task = openat(transfers, record.id, flags)
      guard task >= 0 else { return }
      defer { close(task) }
      guard privateFolder(task) != nil else { return }
      // publication consumes the staged file; a stopped task can still hold it.
      // Never descend into a subdirectory or unlink the published output.
      let names: [String]
      switch options.content {
      case .video: names = ["video.m4s", "audio.m4s", "video.m4s.resume.json", "audio.m4s.resume.json", "output.mp4"]
      case .audio: names = ["audio.m4a", "audio.m4a.resume.json"]
      case .cover: names = ["cover", "cover.resume.json"]
      case .danmaku: names = ["danmaku.xml"]
      case .subtitle: names = ["subtitle.srt"]
      }
      for name in names { unlinkRegular(task, name) }
    }.value
  }
}
