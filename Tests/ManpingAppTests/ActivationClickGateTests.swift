import XCTest

@testable import ManpingApp

@MainActor final class ActivationClickGateTests: XCTestCase {
  func testClickOnInactiveContentWindowSuppressesPlay() {
    let context = ActivationClickGate.ClickContext(
      clickedWindowNumber: 1, keyWindowNumber: 2, clickedIsContentWindow: true)
    XCTAssertTrue(context.shouldSuppressPlay)
  }

  func testClickOnActiveWindowPlays() {
    let context = ActivationClickGate.ClickContext(
      clickedWindowNumber: 2, keyWindowNumber: 2, clickedIsContentWindow: true)
    XCTAssertFalse(context.shouldSuppressPlay)
  }

  func testClickOnMenuWindowPlays() {
    // Context menus and sheets have their own window; clicking one is not a window activation.
    let context = ActivationClickGate.ClickContext(
      clickedWindowNumber: 3, keyWindowNumber: 2, clickedIsContentWindow: false)
    XCTAssertFalse(context.shouldSuppressPlay)
  }

  func testClickWithoutAKeyWindowPlays() {
    let context = ActivationClickGate.ClickContext(
      clickedWindowNumber: 1, keyWindowNumber: nil, clickedIsContentWindow: true)
    XCTAssertFalse(context.shouldSuppressPlay)
    let noWindow = ActivationClickGate.ClickContext(
      clickedWindowNumber: nil, keyWindowNumber: 2, clickedIsContentWindow: true)
    XCTAssertFalse(noWindow.shouldSuppressPlay)
  }

  func testSuppressionExpires() {
    XCTAssertTrue(ActivationClickGate.isSuppressed(now: 10, until: 12))
    XCTAssertFalse(ActivationClickGate.isSuppressed(now: 12, until: 12))
    XCTAssertFalse(ActivationClickGate.isSuppressed(now: 13, until: 12))
    XCTAssertFalse(ActivationClickGate.isSuppressed(now: 1, until: 0))
  }
}
