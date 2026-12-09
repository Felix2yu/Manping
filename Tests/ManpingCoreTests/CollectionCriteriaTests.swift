import Foundation
import XCTest
@testable import ManpingCore

private func entry(_ id: String, partition: String? = nil, duration: Int = 0, addedAt: Int64? = nil) -> LibraryEntry {
  .video(Video(bvid: id, title: id, duration: duration, partitionName: partition), addedAt: addedAt)
}

final class CollectionCriteriaTests: XCTestCase, @unchecked Sendable {
  private let rows: [LibraryEntry] = [
    entry("a", partition: "知识", duration: 600, addedAt: 300),
    entry("b", partition: "生活", duration: 60, addedAt: 100),
    entry("c", duration: 1234, addedAt: 200),
    entry("d", partition: "知识", duration: 600, addedAt: nil),
    entry("e", partition: "知识", duration: 0, addedAt: 400)
  ]

  func testDefaultCriteriaKeepEveryRowInItsOwnOrder() {
    let kept = CollectionCriteria().apply(to: rows)
    XCTAssertEqual(kept.map(\.id), rows.map(\.id))
    XCTAssertTrue(CollectionCriteria().isEmpty)
    XCTAssertTrue(CollectionCriteria().isDefaultOrder)
  }

  func testPartitionKeepsOnlyThatPartitionAndGathersNamelessRows() {
    XCTAssertEqual(CollectionCriteria(partition: "知识").apply(to: rows).map(\.id), ["a", "d", "e"])
    XCTAssertEqual(CollectionCriteria(partition: CollectionCriteria.unknownPartition).apply(to: rows).map(\.id), ["c"])
  }

  func testDurationBandsLeaveUnknownLengthsOut() {
    func ids(_ duration: ArchiveDurationFilter) -> [String] {
      CollectionCriteria(duration: duration).apply(to: rows).map(\.id)
    }
    XCTAssertEqual(ids(.upTo5Minutes), ["b"])
    XCTAssertEqual(ids(.fiveToTwentyMinutes), ["a", "d"])
    XCTAssertEqual(ids(.twentyToSixtyMinutes), ["c"])
    XCTAssertEqual(ids(.overSixtyMinutes), [])
  }

  func testPartitionsCountWhatIsLoadedHeaviestFirst() {
    XCTAssertEqual(CollectionCriteria.partitions(in: rows),
      [CollectionPartition(name: "知识", count: 3), CollectionPartition(name: "未知分区", count: 1),
       CollectionPartition(name: "生活", count: 1)])
  }

  func testAddedTimeOrderPutsRowsWithoutAStampLast() {
    XCTAssertEqual(CollectionCriteria(sort: .newestFirst).apply(to: rows).map(\.id), ["e", "a", "c", "b", "d"])
    XCTAssertEqual(CollectionCriteria(sort: .oldestFirst).apply(to: rows).map(\.id), ["b", "c", "a", "e", "d"])
  }

  func testDurationOrderKeepsEqualLengthsInArrivalOrder() {
    XCTAssertEqual(CollectionCriteria(sort: .longestFirst).apply(to: rows).map(\.id), ["c", "a", "d", "b", "e"])
    XCTAssertEqual(CollectionCriteria(sort: .shortestFirst).apply(to: rows).map(\.id), ["b", "a", "d", "c", "e"])
  }

  func testConditionsNarrowBeforeTheOrderIsApplied() {
    let criteria = CollectionCriteria(partition: "知识", duration: .fiveToTwentyMinutes, sort: .oldestFirst)
    XCTAssertFalse(criteria.isEmpty)
    XCTAssertFalse(criteria.isDefaultOrder)
    XCTAssertEqual(criteria.apply(to: rows).map(\.id), ["a", "d"])
  }
}
