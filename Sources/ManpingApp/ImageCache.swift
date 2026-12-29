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

/// One URL can be displayed at several sizes (a grid cover and a reader preview). Variants share
/// the downloaded bytes while keeping decoded bitmaps proportionate to their display size.
private struct ImageVariant: Hashable, Sendable {
  let url: URL
  let maxPixelSize: Int

  init(url: URL, maxPixelSize: Int) {
    self.url = url
    self.maxPixelSize = max(1, maxPixelSize)
  }
}

/// The decoded-image memory tier. It is lock-protected rather than actor-isolated so a view can
/// read it synchronously: a cover that is already decoded draws in a cell's first frame instead of
/// a placeholder frame followed by an asynchronous swap and a second render.
private final class DecodedImageMemory: @unchecked Sendable {
  // The dictionary owns each entry. Weak links keep recency updates constant-time without
  // retaining evicted bitmaps or recursively destroying a long chain on clear.
  private final class Entry {
    let key: ImageVariant
    let image: DecodedImage
    weak var older: Entry?
    weak var newer: Entry?

    init(_ key: ImageVariant, _ image: DecodedImage) {
      self.key = key
      self.image = image
    }
  }
  private let lock = NSLock()
  private var entries: [ImageVariant: Entry] = [:]
  private var oldest: Entry?
  private var newest: Entry?
  private var cost = 0
  private let limit: Int
  init(limit: Int) { self.limit = limit }

  func image(for key: ImageVariant) -> DecodedImage? {
    lock.lock(); defer { lock.unlock() }
    guard let entry = entries[key] else { return nil }
    if entry !== newest {
      unlink(entry)
      append(entry)
    }
    return entry.image
  }
  func insert(_ image: DecodedImage, for key: ImageVariant) {
    // A full-resolution preview can still be delivered without evicting the entire cache.
    guard image.cost <= limit else { return }
    lock.lock(); defer { lock.unlock() }
    if let old = entries[key] {
      unlink(old)
      cost -= old.image.cost
    }
    let entry = Entry(key, image)
    entries[key] = entry
    append(entry)
    cost += image.cost
    // One large preview can displace thousands of small avatars. Do not rescan all
    // remaining entries for each eviction while the UI is waiting to read this tier.
    while cost > limit, let victim = oldest {
      unlink(victim)
      cost -= victim.image.cost
      entries[victim.key] = nil
    }
  }
  func removeAll() {
    lock.lock(); defer { lock.unlock() }
    oldest = nil; newest = nil
    entries.removeAll(); cost = 0
  }

  // Both helpers are called only with the lock held.
  private func unlink(_ entry: Entry) {
    let older = entry.older, newer = entry.newer
    if let older { older.newer = newer } else { oldest = newer }
    if let newer { newer.older = older } else { newest = older }
    entry.newer = nil
  }
  private func append(_ entry: Entry) {
    entry.older = newest
    newest?.newer = entry
    newest = entry
    if oldest == nil { oldest = entry }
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
  /// Network and disk reads can overlap. Stagger the medium-sized bitmaps that a grid row
  /// would otherwise decode and hand back to SwiftUI all at once. Small icons and large
  /// reader images do not have to wait for this queue.
  private actor CoverDecoder {
    func decode(_ data: Data, variant: ImageVariant) throws -> DecodedImage {
      try Task.checkCancellation()
      guard let image = ImageCache.decode(data, variant: variant) else {
        throw URLError(.cannotDecodeContentData)
      }
      return image
    }
  }
  private nonisolated let coverDecoder = CoverDecoder()
  private struct Waiter {
    let variant: ImageVariant
    let continuation: CheckedContinuation<DecodedImage, Error>
  }
  private struct Flight {
    let id = UUID()
    var waiters: [UUID: Waiter] = [:]
  }

  private var pending: [String: Flight] = [:]
  private var queue: [String] = []
  // A cancelled worker keeps its slot until its I/O or synchronous decode actually returns.
  private var running: [UUID: Task<Void, Never>] = [:]
  private var clearing = false
  private var generation: UInt64 = 0
  /// Keyed by the final request URL + display size so the synchronous lookup needs no hashing.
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

  func imageForReader(for url: URL, maxPixelSize: Int = 960) async throws -> CGImage {
    try await image(for: url, maxPixelSize: maxPixelSize).image
  }
  /// An already decoded image, without waiting; nil when it must be loaded or decoded.
  nonisolated func cachedImage(for url: URL, maxPixelSize: Int = 960) -> CGImage? {
    let request = Self.requestURL(for: url)
    return memory.image(for: ImageVariant(url: request, maxPixelSize: maxPixelSize))?.image
  }

  func clear() async throws {
    guard !clearing else { return }
    clearing = true; generation &+= 1
    defer { clearing = false }
    // A closed settings sheet cancels its task; the user still asked for the cache to be gone.
    try await withTaskCancellationShield {
      let workers = Array(running.values)
      for worker in workers { worker.cancel() }
      for flight in pending.values {
        for waiter in flight.waiters.values { waiter.continuation.resume(throwing: CancellationError()) }
      }
      pending.removeAll()
      queue.removeAll()
      for worker in workers { await worker.value }
      memory.removeAll(); Self.trimDebt.reset()
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
    }
  }

  fileprivate func image(for original: URL, maxPixelSize: Int = 960) async throws -> DecodedImage {
    try Task.checkCancellation()
    guard !clearing else { throw CancellationError() }
    let revision = generation
    let url = Self.requestURL(for: original)
    let variant = ImageVariant(url: url, maxPixelSize: maxPixelSize)
    let key = url.absoluteString
    if let image = memory.image(for: variant) { return image }
    if DebugUIFixtures.enabled, url.host == "fixture.invalid", url.pathComponents.contains("emote") {
      guard let image = Self.fixtureEmote(heart: url.lastPathComponent == "heart") else {
        throw URLError(.cannotDecodeContentData)
      }
      memory.insert(image, for: variant)
      return image
    }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<DecodedImage, Error>) in
        guard !Task.isCancelled, !clearing, revision == generation else {
          continuation.resume(throwing: CancellationError())
          return
        }
        if pending[key] == nil {
          pending[key] = Flight()
          queue.append(key)
        }
        pending[key]?.waiters[id] = Waiter(variant: variant, continuation: continuation)
        startQueued()
      }
    } onCancel: {
      Task { await self.cancel(id, for: key) }
    }
  }

  func waiterCount(for url: URL) -> Int { pending[Self.requestURL(for: url).absoluteString]?.waiters.count ?? 0 }

  private func cancel(_ waiterID: UUID, for key: String) {
    guard let waiter = pending[key]?.waiters.removeValue(forKey: waiterID) else { return }
    waiter.continuation.resume(throwing: CancellationError())
    if pending[key]?.waiters.isEmpty == true, let flight = pending.removeValue(forKey: key) {
      if let task = running[flight.id] { task.cancel() }
      else { queue.removeAll { $0 == key } }
    }
  }

  private func startQueued() {
    while running.count < 6, !queue.isEmpty {
      let key = queue.removeFirst()
      guard let id = pending[key]?.id else { continue }
      running[id] = Task.detached(priority: .utility) {
        do {
          try await self.load(key, id: id)
          await self.finish(key, id: id, error: nil)
        } catch {
          await self.finish(key, id: id, error: error)
        }
      }
    }
  }

  private func finish(_ key: String, id: UUID, error: Error?) {
    running[id] = nil
    if let error, pending[key]?.id == id, let flight = pending.removeValue(forKey: key) {
      for waiter in flight.waiters.values { waiter.continuation.resume(throwing: error) }
    }
    startQueued()
  }

  private func nextVariant(for key: String, id: UUID) -> ImageVariant? {
    guard let flight = pending[key], flight.id == id else { return nil }
    return flight.waiters.values.first?.variant
  }

  private func publish(_ image: DecodedImage, for variant: ImageVariant, id: UUID) {
    let key = variant.url.absoluteString
    guard let flight = pending[key], flight.id == id else { return }
    let matching = flight.waiters.filter { $0.value.variant == variant }
    if !matching.isEmpty { memory.insert(image, for: variant) }
    for (waiterID, waiter) in matching {
      pending[key]?.waiters.removeValue(forKey: waiterID)
      waiter.continuation.resume(returning: image)
    }
    if pending[key]?.waiters.isEmpty == true { pending[key] = nil }
  }

  private nonisolated func load(_ key: String, id: UUID) async throws {
    try Task.checkCancellation()
    guard let variant = await nextVariant(for: key, id: id) else { return }
    let (first, bytes) = try await source(for: variant)
    await publish(first, for: variant, id: id)
    // One URL can be requested at several display sizes at once; reuse the fetched bytes so a
    // second variant decodes without another round trip.
    while let next = await nextVariant(for: key, id: id) {
      try Task.checkCancellation()
      let image: DecodedImage
      if next.maxPixelSize == variant.maxPixelSize { image = first }
      else if let bytes { image = try await decodeForDisplay(bytes, variant: next) }
      else { image = first }
      await publish(image, for: next, id: id)
    }
  }

  private nonisolated func source(for variant: ImageVariant) async throws -> (DecodedImage, Data?) {
    let url = variant.url
    if let fixture = PerformanceCoverData.data(for: url) {
      return (try await decodeForDisplay(fixture, variant: variant), fixture)
    }
    let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    let file = directory.appendingPathComponent(key)
    if let bytes = try? Data(contentsOf: file), let image = try? await decodeForDisplay(bytes, variant: variant) {
      try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
      return (image, bytes)
    }

    try Task.checkCancellation()
    var request = URLRequest(url: url)
    request.timeoutInterval = 25
    request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
    let (bytes, response) = try await URLSession.shared.data(for: request)
    try Task.checkCancellation()
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
      bytes.count <= 10 * 1024 * 1024
    else { throw URLError(.cannotDecodeContentData) }
    let image = try await decodeForDisplay(bytes, variant: variant)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? bytes.write(to: file, options: .atomic)
    // 淘汰只在累计写入达到阈值时才做：逐张枚举排序会把每张新封面的 I/O 放大成
    // 全目录扫描（本机 510 文件/201MB 已越过 200MB 上限）。
    Self.noteDiskWrite(bytes: bytes.count, directory: directory, limit: diskLimit)
    return (image, bytes)
  }

  private nonisolated func decodeForDisplay(_ data: Data, variant: ImageVariant) async throws -> DecodedImage {
    if ThumbnailSize.isGridThumbnail(variant.maxPixelSize) {
      return try await coverDecoder.decode(data, variant: variant)
    }
    try Task.checkCancellation()
    guard let image = Self.decode(data, variant: variant) else { throw URLError(.cannotDecodeContentData) }
    return image
  }

  /// ImageIO 解码是 CPU 密集工作。快速滚动时大量封面同时解码会与主线程布局争抢核心；
  /// 在 utility 线程上限流，等待槽位的时间远小于多出来的解码争抢。
  private nonisolated static let decodeSlots = DispatchSemaphore(value: 6)

  private nonisolated static func decode(_ data: Data, variant: ImageVariant) -> DecodedImage? {
    let grid = ThumbnailSize.isGridThumbnail(variant.maxPixelSize)
    // The grid decoder is already serialised; other variants share a bounded slot pool.
    if !grid { decodeSlots.wait() }
    defer { if !grid { decodeSlots.signal() } }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: variant.maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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

/// Round up to a few shared decode sizes, so dragging a window does not make a new variant per pixel.
enum ThumbnailSize {
  static func isGridThumbnail(_ pixels: Int) -> Bool { (384...640).contains(pixels) }

  static func pixels(longEdge: CGFloat, scale: CGFloat) -> Int {
    let required = longEdge * scale
    guard required.isFinite, required > 0 else { return 960 }
    return [64, 96, 128, 192, 256, 320, 384, 512, 640, 768, 960].first { CGFloat($0) >= required } ?? 960
  }

  /// Mirror LazyVGrid's adaptive columns once per grid, never measure individual scrolling cells.
  static func gridPixels(width: CGFloat, scale: CGFloat, poster: Bool) -> Int {
    guard width.isFinite, width > 0 else { return 512 }
    let minimum = poster ? 148 : Theme.gridMinimum
    let spacing = Theme.gridSpacing
    let columns = max(1, floor((width + spacing) / (minimum + spacing)))
    let cell = (width + spacing) / columns - spacing
    return pixels(longEdge: poster ? cell * 4 / 3 : cell, scale: scale)
  }
}

extension EnvironmentValues {
  @Entry var gridCoverPixels = 960
}

struct GridCover: View {
  let url: URL?
  @Environment(\.gridCoverPixels) private var pixels
  var body: some View { CachedImage(url: url, maxPixelSize: pixels) }
}

/// A fixed-size thumbnail. The frame and decode request always use the same dimensions.
struct Thumbnail: View {
  let url: URL?
  let width: CGFloat
  let height: CGFloat
  @Environment(\.displayScale) private var scale
  var body: some View {
    CachedImage(url: url, maxPixelSize: ThumbnailSize.pixels(longEdge: max(width, height), scale: scale))
      .frame(width: width, height: height)
  }
}

struct CachedImage: View {
  let url: URL?
  private let maxPixelSize: Int
  private struct Request: Equatable {
    let url: URL?
    let pixels: Int
  }
  private enum Phase {
    case ready(URL, CGImage), waiting(URL), failed(URL)
  }
  @State private var phase: Phase?

  init(url: URL?, maxPixelSize: Int = 960) {
    self.url = url
    self.maxPixelSize = maxPixelSize
    // Used only when the view's identity is created: an already decoded image draws at once.
    _phase = State(initialValue: url.flatMap { url in
      ImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize).map { .ready(url, $0) }
    })
  }

  /// Keep the current cover while a higher-resolution variant loads, but never show another URL's image.
  private var image: CGImage? {
    if case .ready(let source, let bitmap) = phase, source == url { return bitmap }
    return nil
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
      } else if case .failed(let source) = phase, source == url {
        Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.tertiary)
      } else if case .waiting(let source) = phase, source == url {
        Image(systemName: "photo").foregroundStyle(.tertiary)
      }

    }.clipped().task(id: Request(url: url, pixels: maxPixelSize)) {
      guard let url else { if phase != nil { phase = nil }; return }
      if DebugUIFixtures.enabled && url.host == "fixture.invalid" && !Self.pipelineFixture(url) { return }
      guard !Task.isCancelled else { return }
      if let cached = ImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
        // Write only on change: an unchanged state write would still re-render the view.
        if image !== cached { phase = .ready(url, cached) }
        return
      }
      if image == nil && phase != nil { phase = nil }
      // Fast disk hits need no placeholder glyph or second layout.
      let reveal = image == nil ? Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(250))
        if !Task.isCancelled { phase = .waiting(url) }
      } : nil
      defer { reveal?.cancel() }
      do {
        let result = try await ImageCache.shared.image(for: url, maxPixelSize: maxPixelSize)
        if ThumbnailSize.isGridThumbnail(maxPixelSize) { await Task.yield() }
        try Task.checkCancellation()
        phase = .ready(url, result.image)
      } catch is CancellationError {} catch {
        if !Task.isCancelled, image == nil { phase = .failed(url) }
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
