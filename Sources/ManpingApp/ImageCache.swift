import AppKit
import CryptoKit
import Foundation
import ImageIO
import ManpingCore
import SwiftUI

/// CGImage is immutable; decoding and all disk work stay off the main actor.
private struct DecodedImage: @unchecked Sendable {
  let image: CGImage
  var cost: Int { image.bytesPerRow * image.height }
}
/// The decoded-image memory tier. It is lock-protected rather than actor-isolated so a view can
/// read it synchronously: a cover that is already decoded draws in a cell's first frame instead of
/// a placeholder frame followed by an asynchronous swap and a second render.
private final class DecodedImageMemory: @unchecked Sendable {
  private struct Entry {
    let image: DecodedImage
    var tick: UInt64
  }
  private let lock = NSLock()
  private var entries: [String: Entry] = [:]
  private var cost = 0
  private var tick: UInt64 = 0
  private let limit: Int
  init(limit: Int) { self.limit = limit }

  func image(for key: String) -> DecodedImage? {
    lock.lock(); defer { lock.unlock() }
    guard var entry = entries[key] else { return nil }
    tick &+= 1; entry.tick = tick; entries[key] = entry
    return entry.image
  }
  /// Least recently used entries go first once the tier exceeds its byte limit.
  func insert(_ image: DecodedImage, for key: String) {
    lock.lock(); defer { lock.unlock() }
    if let old = entries[key] { cost -= old.image.cost }
    tick &+= 1
    entries[key] = Entry(image: image, tick: tick)
    cost += image.cost
    while cost > limit, entries.count > 1, let oldest = entries.min(by: { $0.value.tick < $1.value.tick }) {
      cost -= oldest.value.image.cost
      entries[oldest.key] = nil
    }
  }
  func removeAll() {
    lock.lock(); defer { lock.unlock() }
    entries.removeAll(); cost = 0
  }
}

/// Lock-protected eviction debt. Swift 6 forbids mutable nonisolated statics, so the counters
/// live in a class just like the decoded-image tier does.
private final class TrimDebt: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = 0
  private var last = Date.distantPast

  /// Records a write and reports whether the directory is due for an LRU pass.
  func noteWrite(_ count: Int) -> Bool {
    lock.lock(); defer { lock.unlock() }
    bytes += count
    let now = Date()
    let due = bytes >= 8 * 1024 * 1024 || now.timeIntervalSince(last) >= 300
    if due { bytes = 0; last = now }
    return due
  }

  func reset() {
    lock.lock(); defer { lock.unlock() }
    bytes = 0; last = .distantPast
  }
}

actor ImageCache {
  static let shared = ImageCache()
  private var pending: [String: Task<DecodedImage, Error>] = [:]
  private var clearing = false
  private var generation: UInt64 = 0
  /// Keyed by the final request URL string so the synchronous lookup needs no hashing.
  private nonisolated let memory = DecodedImageMemory(limit: 64 * 1024 * 1024)
  private let diskLimit = 200 * 1024 * 1024
  private let directory = AppIdentity.cachesDirectory
    .appendingPathComponent("Images", isDirectory: true)

  /// Bilibili APIs return many covers as plain `http://` (e.g. `http://i1.hdslb.com/...`), which ATS
  /// blocks. The image CDN serves the same paths over HTTPS, so upgrade instead of relaxing ATS.
  nonisolated static func secured(_ url: URL) -> URL {
    guard url.scheme?.lowercased() == "http",
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return url }
    components.scheme = "https"
    return components.url ?? url
  }

  /// 低流量模式 is committed on the main actor and read synchronously by cover views, so the flag
  /// is lock-protected rather than actor-isolated (the same approach as the decoded-memory tier).
  private final class LowDataFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    func set(_ value: Bool) { lock.withLock { enabled = value } }
    func get() -> Bool { lock.withLock { enabled } }
  }
  private nonisolated static let lowDataFlag = LowDataFlag()
  nonisolated static func setLowDataMode(_ enabled: Bool) { lowDataFlag.set(enabled) }
  /// The URL a cover is actually fetched with. The synchronous lookup and the download share
  /// this key, so toggling the mode naturally uses a separate cache entry for each rendition.
  nonisolated static func requestURL(for url: URL) -> URL {
    let secured = Self.secured(url)
    guard lowDataFlag.get(), let small = LowDataPolicy.smallImageURL(for: secured) else { return secured }
    return small
  }

  func imageForReader(for url: URL) async throws -> CGImage { try await image(for: url).image }
  /// An already decoded image, without waiting; nil when it must be loaded or decoded.
  nonisolated func cachedImage(for url: URL) -> CGImage? {
    memory.image(for: Self.requestURL(for: url).absoluteString)?.image
  }
  func clear() async throws {
    guard !clearing else { return }
    clearing = true; generation &+= 1
    defer { clearing = false }
    // A closed settings sheet cancels its task; the user still asked for the cache to be gone.
    try await withTaskCancellationShield {
      let flights = Array(pending.values)
      for flight in flights { flight.cancel() }
      for flight in flights { _ = await flight.result }
      pending.removeAll(); memory.removeAll(); Self.trimDebt.reset()
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
    }
  }
  fileprivate func image(for original: URL) async throws -> DecodedImage {
    guard !clearing else { throw CancellationError() }
    let revision = generation
    let url = Self.requestURL(for: original)
    let memoryKey = url.absoluteString
    if let image = memory.image(for: memoryKey) { return image }
    let key = SHA256.hash(data: Data(memoryKey.utf8)).map { String(format: "%02x", $0) }
      .joined()
    if DebugUIFixtures.enabled, url.host == "fixture.invalid", url.pathComponents.contains("emote") {
      guard let image = Self.fixtureEmote(heart: url.lastPathComponent == "heart") else {
        throw URLError(.cannotDecodeContentData)
      }
      memory.insert(image, for: memoryKey)
      return image
    }
    if let task = pending[key] {
      return try await awaitFlight(task, key: key, memoryKey: nil, revision: revision)
    }
    let directory = directory
    let diskLimit = diskLimit
    let fixtureCover = PerformanceCoverData.data(for: url)
    let task = Task.detached(priority: .utility) {
      // Scroll diagnostics: decode like a disk hit, never touch the shared cache directory.
      if let fixtureCover {
        guard let image = Self.decode(fixtureCover) else { throw URLError(.cannotDecodeContentData) }
        return image
      }
      let file = directory.appendingPathComponent(key)
      if let data = try? Data(contentsOf: file), let image = Self.decode(data) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return image
      }
      var request = URLRequest(url: url)
      request.timeoutInterval = 25
      request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
      let (data, response) = try await URLSession.shared.data(for: request)
      guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
        data.count <= 10 * 1024 * 1024, let image = Self.decode(data)
      else { throw URLError(.cannotDecodeContentData) }
      try Task.checkCancellation()
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try? data.write(to: file, options: .atomic)
      // 淘汰只在累计写入达到阈值时才做：逐张枚举排序会把每张新封面的 I/O 放大成
      // 全目录扫描（本机 510 文件/201MB 已越过 200MB 上限）。
      Self.noteDiskWrite(bytes: data.count, directory: directory, limit: diskLimit)
      return image
    }
    pending[key] = task
    return try await awaitFlight(task, key: key, memoryKey: memoryKey, revision: revision)
  }

  /// `Task.detached` does not inherit its parent's cancellation: a card that scrolls off
  /// screen would otherwise keep downloading and decoding to completion. Bridge the caller's
  /// cancellation to the flight. `memoryKey` is nil for a second waiter on the same flight —
  /// only the creator owns inserting into the decoded tier and clearing `pending`.
  private func awaitFlight(_ task: Task<DecodedImage, Error>, key: String,
    memoryKey: String?, revision: UInt64) async throws -> DecodedImage {
    try await withTaskCancellationHandler {
      do {
        let image = try await task.value
        guard generation == revision, !clearing else { throw CancellationError() }
        if let memoryKey {
          pending[key] = nil
          memory.insert(image, for: memoryKey)
        }
        return image
      } catch {
        if generation == revision { pending[key] = nil }
        throw error
      }
    } onCancel: {
      task.cancel()
    }
  }

  /// ImageIO 解码是 CPU 密集工作。快速滚动时大量封面同时解码会与主线程布局争抢核心；
  /// 在 utility 线程上限流，等待槽位的时间远小于多出来的解码争抢。
  private nonisolated static let decodeSlots = DispatchSemaphore(value: 6)

  private nonisolated static func decode(_ data: Data) -> DecodedImage? {
    decodeSlots.wait()
    defer { decodeSlots.signal() }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 960,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { return nil }
    return DecodedImage(image: image)
  }
  private nonisolated static func fixtureEmote(heart: Bool) -> DecodedImage? {
    guard let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    if heart {
      context.setFillColor(red: 1, green: 0.25, blue: 0.4, alpha: 1)
      context.move(to: CGPoint(x: 20, y: 4))
      context.addCurve(to: CGPoint(x: 4, y: 28), control1: CGPoint(x: 1, y: 19), control2: CGPoint(x: 1, y: 22))
      context.addCurve(to: CGPoint(x: 20, y: 30), control1: CGPoint(x: 8, y: 39), control2: CGPoint(x: 18, y: 38))
      context.addCurve(to: CGPoint(x: 36, y: 28), control1: CGPoint(x: 22, y: 38), control2: CGPoint(x: 32, y: 39))
      context.addCurve(to: CGPoint(x: 20, y: 4), control1: CGPoint(x: 39, y: 22), control2: CGPoint(x: 39, y: 19))
      context.fillPath()
    } else {
      context.setFillColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)
      context.fillEllipse(in: CGRect(x: 2, y: 2, width: 36, height: 36))
      context.setFillColor(red: 0.15, green: 0.12, blue: 0.1, alpha: 1)
      for x in [12, 25] { context.fillEllipse(in: CGRect(x: x, y: 23, width: 4, height: 5)) }
      context.setStrokeColor(red: 0.15, green: 0.12, blue: 0.1, alpha: 1); context.setLineWidth(2.5)
      context.move(to: CGPoint(x: 11, y: 16))
      context.addCurve(to: CGPoint(x: 29, y: 16), control1: CGPoint(x: 15, y: 7), control2: CGPoint(x: 25, y: 7))
      context.strokePath()
    }
    return context.makeImage().map { DecodedImage(image: $0) }
  }
  /// Disk eviction is amortised: enumerate only after 8 MiB of new covers, or five minutes
  /// after the last pass (which catches a cache that started over the limit). LRU order is
  /// still by modification date.
  private nonisolated static let trimDebt = TrimDebt()

  private nonisolated static func noteDiskWrite(bytes: Int, directory: URL, limit: Int) {
    if trimDebt.noteWrite(bytes) { trimDisk(directory, limit: limit) }
  }

  private nonisolated static func trimDisk(_ directory: URL, limit: Int) {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    else { return }
    let entries = files.compactMap { url -> (URL, Int, Date)? in
      guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
      return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
    }.sorted { $0.2 < $1.2 }
    var total = entries.reduce(0) { $0 + $1.1 }
    for entry in entries where total > limit {
      if (try? FileManager.default.removeItem(at: entry.0)) != nil { total -= entry.1 }
    }
  }
}
struct CachedImage: View {
  let url: URL?
  @State private var image: CGImage?
  @State private var failed = false
  /// The placeholder glyph appears only when a load is actually slow (network), so memory and
  /// disk hits do not draw and then replace a symbol for a frame or two while a grid scrolls.
  @State private var waiting = false

  init(url: URL?) {
    self.url = url
    // Used only when the view's identity is created: an already decoded image draws at once.
    _image = State(initialValue: url.flatMap { ImageCache.shared.cachedImage(for: $0) })
  }

  var body: some View {
    ZStack {
      // An opaque photo covers the tint completely; skipping it saves a layer per grid cell.
      if !(image.map(Self.isOpaque) ?? false) { Rectangle().fill(.gray.opacity(0.12)) }
      if DebugUIFixtures.enabled, url?.host == "fixture.invalid", !Self.pipelineFixture(url) {
        if PerformanceOptions.requested, url?.pathComponents.contains("cover") == true,
          let cover = PerformanceArtwork.cover(Int(url?.lastPathComponent ?? "0") ?? 0) {
          Image(nsImage: cover).resizable().scaledToFill()
        } else {
          DebugFixtureImage(index: Int(url?.lastPathComponent ?? "0") ?? 0, avatar: url?.pathComponents.contains("avatar") == true)
        }
      } else if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFill()
      } else if failed || waiting {
        Image(systemName: failed ? "photo.badge.exclamationmark" : "photo").foregroundStyle(.tertiary)
      }

    }.clipped().task(id: url) {
      guard let url else { image = nil; failed = false; waiting = false; return }
      if DebugUIFixtures.enabled && url.host == "fixture.invalid" && !Self.pipelineFixture(url) { return }
      if let cached = ImageCache.shared.cachedImage(for: url) {
        // Write only on change: an unchanged state write would still re-render the view.
        if image !== cached { image = cached }
        if failed { failed = false }
        if waiting { waiting = false }
        return
      }
      if image != nil { image = nil }
      if failed { failed = false }
      let reveal = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(250))
        if !Task.isCancelled { waiting = true }
      }
      defer { reveal.cancel() }
      do {
        let result = try await ImageCache.shared.image(for: url)
        try Task.checkCancellation()
        reveal.cancel()
        image = result.image
        if waiting { waiting = false }
      } catch is CancellationError {} catch {
        reveal.cancel()
        failed = true
        if waiting { waiting = false }
      }
    }
  }
  private static func isOpaque(_ image: CGImage) -> Bool {
    [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
  }
  /// `--perf-covers pipeline` sends fixture covers through the production loading path.
  private static func pipelineFixture(_ url: URL?) -> Bool {
    PerformanceOptions.coverPipeline && url?.pathComponents.contains("cover") == true
  }
}
