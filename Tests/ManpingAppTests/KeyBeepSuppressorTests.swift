import AppKit
import XCTest

@testable import ManpingApp

@MainActor final class KeyBeepSuppressorTests: XCTestCase {
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        return window
    }

    private func keyDown() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}",
            isARepeat: false, keyCode: 124)!
    }

    private final class RecordingResponder: NSResponder {
        var receivedKeyDown = false
        override func keyDown(with event: NSEvent) { receivedKeyDown = true }
    }

    func testAdoptPutsSilentSinkBehindWindowAndKeepsOriginalChain() {
        let window = makeWindow()
        defer { window.close() }
        let original = RecordingResponder()
        window.nextResponder = original

        KeyBeepSuppressor.adopt(window)
        let sink = window.nextResponder as? KeyFallthroughSink
        XCTAssertNotNil(sink)
        XCTAssertTrue(sink?.nextResponder === original, "原响应者应保留在静默响应者之后")

        KeyBeepSuppressor.adopt(window)
        XCTAssertTrue(window.nextResponder === sink, "重复调用不应叠加新的响应者")
        XCTAssertTrue(window.nextResponder?.nextResponder === original)
    }

    func testSinkSwallowsKeyEventsInsteadOfForwardingThem() {
        let window = makeWindow()
        defer { window.close() }
        let original = RecordingResponder()
        window.nextResponder = original

        KeyBeepSuppressor.adopt(window)
        window.nextResponder?.keyDown(with: keyDown())
        XCTAssertFalse(original.receivedKeyDown, "未处理的按键应在静默响应者处停下，不再触发系统提示音")
    }

    func testRegularWindowsAreEligibleAndSystemPanelsAreNot() {
        let window = makeWindow()
        defer { window.close() }
        XCTAssertTrue(KeyBeepSuppressor.isEligible(window))
        XCTAssertFalse(KeyBeepSuppressor.isEligible(NSSavePanel()))
    }
}
