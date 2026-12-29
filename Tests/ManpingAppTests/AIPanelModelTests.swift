import Foundation
import XCTest
@testable import ManpingApp

@MainActor final class AIPanelModelTests: XCTestCase {
  func testStreamingDeltasPublishAsOneBatchWithoutAnotherEvent() async throws {
    var batches: [String] = []
    let buffer = AITextDeltaBuffer { batches.append($0) }
    let deltas = (0..<100).map { "\($0) " }
    for delta in deltas { buffer.append(delta) }
    XCTAssertTrue(batches.isEmpty)
    // The timer must publish even when the next token is slow or never comes.
    for _ in 0..<200 {
      if !batches.isEmpty { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(batches, [deltas.joined()])
    buffer.append("tail")
    buffer.flush()
    XCTAssertEqual(batches, [deltas.joined(), "tail"])
  }

  func testFlushPublishesTailOnceAndOldTimerCannotChangeNextRun() async throws {
    var batches: [String] = []
    let buffer = AITextDeltaBuffer { batches.append($0) }
    buffer.append("old")
    buffer.append(" tail")
    buffer.flush()
    buffer.flush()
    XCTAssertEqual(batches, ["old tail"])
    buffer.append("new")
    buffer.append(" run")
    for _ in 0..<200 {
      if batches.count >= 2 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(batches, ["old tail", "new run"])
    buffer.flush()
    XCTAssertEqual(batches, ["old tail", "new run"])
  }
}
