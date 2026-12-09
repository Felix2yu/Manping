import Foundation

/// How a collection page orders its rows. `.server` keeps the order the account returns, so an
/// untouched list never moves under the pointer.
public enum CollectionSort: String, CaseIterable, Identifiable, Sendable {
  case server, newestFirst, oldestFirst, longestFirst, shortestFirst

  public var id: String { rawValue }
  /// A short name for the toolbar: long enough to say what the list is ordered by.
  public var toolbarTitle: String {
    switch self {
    case .server: "默认顺序"
    case .newestFirst: "最新加入"
    case .oldestFirst: "最早加入"
    case .longestFirst: "最长优先"
    case .shortestFirst: "最短优先"
    }
  }
  public var title: String {
    switch self {
    case .server: "默认顺序"
    case .newestFirst: "加入时间 · 新 → 旧"
    case .oldestFirst: "加入时间 · 旧 → 新"
    case .longestFirst: "时长 · 长 → 短"
    case .shortestFirst: "时长 · 短 → 长"
    }
  }
}

/// One 分区 of a collection, with how many rows it holds.
public struct CollectionPartition: Identifiable, Equatable, Sendable {
  public let name: String
  public let count: Int
  public var id: String { name }

  public init(name: String, count: Int) { self.name = name; self.count = count }
}

/// The 分区 / 时长 / 排序 conditions a collection page can apply itself. Bilibili's own
/// 稍后再看 endpoint takes none of them, so these work on the rows the page has read.
public struct CollectionCriteria: Equatable, Sendable {
  /// Rows whose list carries no partition name are gathered here so they stay reachable.
  public static let unknownPartition = "未知分区"

  public var partition = ""
  public var duration = ArchiveDurationFilter.all
  public var sort = CollectionSort.server

  public init(partition: String = "", duration: ArchiveDurationFilter = .all, sort: CollectionSort = .server) {
    self.partition = partition; self.duration = duration; self.sort = sort
  }

  /// Only the narrowing conditions: another order hides nothing.
  public var isEmpty: Bool { partition.isEmpty && duration == .all }
  public var isDefaultOrder: Bool { sort == .server }

  public static func partition(of video: Video) -> String {
    let name = video.partitionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? unknownPartition : name
  }

  /// The partitions present in `entries`, most filled first, so the picker only offers
  /// conditions that can actually match what is loaded.
  public static func partitions(in entries: [LibraryEntry]) -> [CollectionPartition] {
    var counts: [String: Int] = [:]
    for case .video(let video) in entries.map(\.destination) {
      counts[partition(of: video), default: 0] += 1
    }
    return counts.map { CollectionPartition(name: $0.key, count: $0.value) }
      .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
  }

  public func matches(_ entry: LibraryEntry) -> Bool {
    guard case .video(let video) = entry.destination else { return isEmpty }
    if !partition.isEmpty, Self.partition(of: video) != partition { return false }
    return duration.contains(video.duration)
  }

  public func apply(to entries: [LibraryEntry]) -> [LibraryEntry] {
    let kept = isEmpty ? entries : entries.filter(matches)
    switch sort {
    case .server: return kept
    case .newestFirst: return Self.ordered(kept, by: { $0.addedAt }, ascending: false)
    case .oldestFirst: return Self.ordered(kept, by: { $0.addedAt }, ascending: true)
    case .longestFirst: return Self.ordered(kept, by: { Self.seconds(of: $0) }, ascending: false)
    case .shortestFirst: return Self.ordered(kept, by: { Self.seconds(of: $0) }, ascending: true)
    }
  }

  private static func seconds(of entry: LibraryEntry) -> Int? {
    guard case .video(let video) = entry.destination, video.duration > 0 else { return nil }
    return video.duration
  }

  /// Equal values keep the order they arrived in, and a row without the value waits at the end
  /// whichever way the list is turned.
  private static func ordered<Value: Comparable>(
    _ entries: [LibraryEntry], by value: (LibraryEntry) -> Value?, ascending: Bool
  ) -> [LibraryEntry] {
    let values = entries.map(value)
    return entries.indices.sorted { left, right in
      switch (values[left], values[right]) {
      case (nil, nil): return left < right
      case (nil, _): return false
      case (_, nil): return true
      case (let x?, let y?): return x == y ? left < right : (ascending ? x < y : x > y)
      }
    }.map { entries[$0] }
  }
}
