import AppKit
import XCTest

@testable import ManpingApp

@MainActor final class PlaybackKeyboardShortcutTests: XCTestCase {
  private func event(_ key: String, modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
      context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)!
  }

  func testClientShortcuts() {
    let cases: [(String, NSEvent.ModifierFlags, PlaybackShortcut)] = [
      ("a", [], .home), ("b", [], .player), ("g", [], .zoom), ("s", [], .compact),
      ("x", [], .info), ("c", [], .comments), ("v", [], .share), ("d", [], .toggleDanmaku),
      ("p", [], .detached),
      ("m", [], .mute), ("f", [], .fullScreen), ("\u{1b}", [], .exitFullScreen),
      ("\t", .control, .cycleWindows),
    ]
    for (key, modifiers, expected) in cases {
      XCTAssertEqual(PlaybackShortcut.match(event(key, modifiers: modifiers, keyCode: key == "\t" ? 48 : 0)), expected)
    }
  }

  func testPlayerShortcutsAndModifiedVariants() {
    let left = "\u{f703}", right = "\u{f702}", up = "\u{f700}", down = "\u{f701}"
    let cases: [(String, NSEvent.ModifierFlags, PlaybackShortcut)] = [
      ("q", [], .like), ("w", [], .coin), ("e", [], .favorite), ("r", [], .triple),
      (" ", [], .playPause), ("\r", [], .composeDanmaku),
      (left, [], .seekBackward), (right, [], .seekForward), (up, [], .volumeUp), (down, [], .volumeDown),
      (left, [.shift, .function], .speedDown), (right, [.shift, .function], .speedUp),
      (up, [.shift, .function], .volumeUp), (down, [.shift, .function], .volumeDown),
      ("[", [], .previousAdjacent), ("]", [], .nextAdjacent),
      ("<", [], .previousAdjacent), (">", [], .nextAdjacent),
      ("<", .shift, .previousHistory), (">", .shift, .nextHistory),
    ]
    for (key, modifiers, expected) in cases {
      XCTAssertEqual(PlaybackShortcut.match(event(key, modifiers: modifiers)), expected)
    }
  }

  func testAdjacentPartKeysUsePhysicalKeyCodes() {
    XCTAssertEqual(PlaybackShortcut.match(event(",", keyCode: 43)), .previousAdjacent)
    XCTAssertEqual(PlaybackShortcut.match(event(".", keyCode: 45)), .nextAdjacent)
    XCTAssertEqual(PlaybackShortcut.match(event("]", keyCode: 30)), .nextAdjacent)
    XCTAssertEqual(PlaybackShortcut.match(event("[", keyCode: 33)), .previousAdjacent)
    XCTAssertEqual(PlaybackShortcut.match(event("<", modifiers: .shift, keyCode: 43)), .previousHistory)
    XCTAssertEqual(PlaybackShortcut.match(event(">", modifiers: .shift, keyCode: 45)), .nextHistory)
  }

  func testArrowShortcutsUsePhysicalKeyCodes() {
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f703}", keyCode: 124)), .seekForward)
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f702}", modifiers: .shift, keyCode: 123)), .speedDown)
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f703}", modifiers: .shift, keyCode: 124)), .speedUp)
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f701}", modifiers: .shift, keyCode: 125)), .volumeUp)
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f700}", modifiers: .shift, keyCode: 126)), .volumeDown)
  }

  func testShiftNumberKeysUsePhysicalKeyCodes() {
    XCTAssertEqual(PlaybackShortcut.match(event("!", modifiers: .shift, keyCode: 18)), .normalSpeed)
    XCTAssertEqual(PlaybackShortcut.match(event("@", modifiers: .shift, keyCode: 19)), .doubleSpeed)
    XCTAssertNil(PlaybackShortcut.match(event("1", modifiers: .shift, keyCode: 0)))
  }

  func testSystemShortcutsAndUnknownKeysAreNotIntercepted() {
    for modifiers in [NSEvent.ModifierFlags.command, [.command, .shift], .option] {
      XCTAssertNil(PlaybackShortcut.match(event("q", modifiers: modifiers)))
    }
    XCTAssertNil(PlaybackShortcut.match(event("q", modifiers: .control)))
    XCTAssertNil(PlaybackShortcut.match(event("z")))
  }

  func testCapsLockDoesNotDisableShortcuts() {
    XCTAssertEqual(PlaybackShortcut.match(event("Q", modifiers: .capsLock)), .like)
  }

  func testFunctionAndNumericPadFlagsDoNotDisablePlaybackKeys() {
    XCTAssertEqual(PlaybackShortcut.match(event(" ", modifiers: .numericPad, keyCode: 49)), .playPause)
    XCTAssertEqual(PlaybackShortcut.match(event("\u{f702}", modifiers: .function, keyCode: 124)), .seekForward)
    XCTAssertEqual(PlaybackShortcut.match(event("\r", modifiers: .numericPad, keyCode: 76)), .composeDanmaku)
  }

  func testEditableTextBlocksPlaybackShortcuts() {
    let editor = NSTextView(frame: .zero)
    editor.isEditable = true
    XCTAssertTrue(PlaybackKeyboardInput.blocksShortcut(editor))
    editor.isEditable = false
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(editor))
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(nil))
  }

  func testPlayPauseResignsFocusedControl() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false)
    // Under ARC, letting close() also release the window double-frees it when the local
    // reference goes out of scope, which crashes XCTest while draining its autorelease pool.
    window.isReleasedWhenClosed = false
    defer { window.close() }
    // SwiftUI buttons focus a key-view proxy, not necessarily an NSButton.
    let control = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
    window.contentView?.addSubview(control)
    window.makeFirstResponder(control)
    XCTAssertTrue(window.firstResponder === control)

    PlaybackKeyboardInput.resignFocusForPlayPause(in: window)
    XCTAssertFalse(window.firstResponder === control)
  }

  func testStaleTextFocusIsDroppedBeforeRekeyingWindow() {
    let window = makeTestWindow()
    defer { window.close() }
    let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 100, height: 24))
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)
    XCTAssertTrue(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))

    PlaybackKeyboardInput.resignStaleTextFocus(in: window)
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))
    // A window whose focus is not an editor stays untouched.
    let control = NSView(frame: NSRect(x: 10, y: 50, width: 40, height: 20))
    window.contentView?.addSubview(control)
    window.makeFirstResponder(control)
    PlaybackKeyboardInput.resignStaleTextFocus(in: window)
    XCTAssertTrue(window.firstResponder === control)
  }

  /// The 「A 回主页」 leak: re-keying a window resurrects its stale field editor and the pending
  /// character lands in it. Dropping the editor before (and after) the re-key must leave nothing
  /// editable for the resurrected focus to land in.
  func testRekeyingWindowKeepsDroppedTextFocusDropped() {
    let window = makeTestWindow()
    defer { window.close() }
    let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 100, height: 24))
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)

    PlaybackKeyboardInput.resignStaleTextFocus(in: window)
    window.makeKeyAndOrderFront(nil)
    PlaybackKeyboardInput.resignStaleTextFocus(in: window)
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))
  }

  func testOutsideClickReleasesFieldFocus() {
    let window = makeTestWindow()
    defer { window.close() }
    let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 100, height: 24))
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)
    // A click inside the focused field keeps it (caret placement, selection).
    let inside = field.convert(field.bounds, to: nil)
    PlaybackKeyboardInput.resignFocusForOutsideClick(click(in: window, at: NSPoint(x: inside.midX, y: inside.midY)))
    XCTAssertTrue(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))
    // A click elsewhere in the same window releases it.
    PlaybackKeyboardInput.resignFocusForOutsideClick(click(in: window, at: NSPoint(x: 180, y: 80)))
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))
    // A click in a window without a focused editor is a no-op, not a crash.
    PlaybackKeyboardInput.resignFocusForOutsideClick(click(in: window, at: NSPoint(x: 180, y: 80)))
    XCTAssertFalse(PlaybackKeyboardInput.blocksShortcut(window.firstResponder))
  }

  /// 收藏夹等 sheet、弹窗保留原生按键：Esc 在那里取消对话框，而不是被路由当成退出播放
  /// 连带关掉独立窗口。
  func testKeysRouteOnlyToContentWindows() {
    let content = makeTestWindow()
    let sheet = makeTestWindow()
    defer { content.close(); sheet.close() }
    XCTAssertTrue(PlaybackKeyboardInput.routesKeys(to: content, contentWindows: [content]))
    XCTAssertFalse(PlaybackKeyboardInput.routesKeys(to: sheet, contentWindows: [content]))
    XCTAssertFalse(PlaybackKeyboardInput.routesKeys(to: sheet, contentWindows: []),
      "辅助窗口不在内容窗口列表里，按键原样放行")
  }

  private func makeTestWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false)
    // Under ARC, letting close() also release the window double-frees it when the local
    // reference goes out of scope, which crashes XCTest while draining its autorelease pool.
    window.isReleasedWhenClosed = false
    window.contentView = NSView()
    // The click event needs a real window number to resolve `event.window`.
    window.orderFrontRegardless()
    return window
  }

  private func click(in window: NSWindow, at location: NSPoint) -> NSEvent {
    NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1.0)!
  }

  func testHeldKeyMatchesOnlyItsOwnRelease() {
    let right = event(rightKey, keyCode: 124)
    XCTAssertTrue(PlaybackShortcut.seekForward.matchesKeyUp(right))
    XCTAssertFalse(PlaybackShortcut.like.matchesKeyUp(right))
    XCTAssertTrue(PlaybackShortcut.like.matchesKeyUp(event("q")))
    XCTAssertTrue(PlaybackShortcut.triple.matchesKeyUp(event("r")))
  }

  /// Menu key equivalents are stored unshifted: ⇧⌘[ must resolve to the item for "[".
  func testMenuKeyCharacterUndoesShift() {
    XCTAssertEqual(AppDelegate.menuKeyCharacter(event("[", modifiers: .command), flags: .command), "[")
    XCTAssertEqual(AppDelegate.menuKeyCharacter(event("{", modifiers: [.command, .shift]),
      flags: [.command, .shift]), "[")
    XCTAssertEqual(AppDelegate.menuKeyCharacter(event("Q", modifiers: .command), flags: .command), "q")
    XCTAssertNil(AppDelegate.menuKeyCharacter(event("", modifiers: .command), flags: .command))
  }

  /// 监听闭包返回 nil 表示按键已被消费；可选链会把 nil 扁平化成"原样返回"，让事件继续送到
  /// AppKit 并触发提示音，因此监听入口必须保持 nil 语义。
  func testMonitorKeepsConsumedEventsDropped() {
    let press = event("a")
    XCTAssertNil(PlaybackKeyboardRouter.monitor(press, through: { _ in nil }))
    XCTAssertTrue(PlaybackKeyboardRouter.monitor(press, through: { $0 }) === press)
  }

  private let rightKey = "\u{f702}"
}
