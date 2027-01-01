import AppKit

struct PlaybackPageShortcutActions {
  let registrationID: UUID
  let mediaID: String
  var toggleInfo: (() -> Void)? = nil
  var toggleComments: (() -> Void)? = nil
  var like: (() -> Void)? = nil
  var coin: (() -> Void)? = nil
  var favorite: (() -> Void)? = nil
  var triple: (() -> Void)? = nil
  var composeDanmaku: (() -> Void)? = nil

  init(registrationID: UUID = UUID(), mediaID: String,
    toggleInfo: (() -> Void)? = nil, toggleComments: (() -> Void)? = nil,
    like: (() -> Void)? = nil, coin: (() -> Void)? = nil,
    favorite: (() -> Void)? = nil, triple: (() -> Void)? = nil,
    composeDanmaku: (() -> Void)? = nil) {
    self.registrationID = registrationID; self.mediaID = mediaID
    self.toggleInfo = toggleInfo; self.toggleComments = toggleComments
    self.like = like; self.coin = coin; self.favorite = favorite; self.triple = triple
    self.composeDanmaku = composeDanmaku
  }
}

enum PlaybackShortcut: Equatable, CaseIterable {
  case home, player, cycleWindows, zoom, compact, detached, info, comments, share, copyShareLink
  case speedUp, speedDown, volumeUp, volumeDown
  case previousAdjacent, nextAdjacent, previousHistory, nextHistory
  case like, coin, favorite, triple, playPause, seekBackward, seekForward
  case exitFullScreen, fullScreen, mute, composeDanmaku, toggleDanmaku
  case normalSpeed, doubleSpeed

  static func match(_ event: NSEvent) -> Self? {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .function, .numericPad])
    let shifted = flags.contains(.shift)
    if flags.contains(.command) || flags.contains(.option) { return nil }
    if flags.contains(.control) {
      return event.keyCode == 48 && !shifted ? .cycleWindows : nil
    }
    guard flags.isEmpty || shifted, let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
    if shifted {
      switch event.keyCode {
      case 18: return .normalSpeed
      case 19: return .doubleSpeed
      case 43: return .previousHistory
      case 45: return .nextHistory
      case 123: return .speedDown
      case 124: return .speedUp
      case 125: return .volumeUp
      case 126: return .volumeDown
      default: break
      }
      switch key {
      case "\u{f702}": return .speedUp
      case "\u{f703}": return .speedDown
      case "\u{f700}": return .volumeUp
      case "\u{f701}": return .volumeDown
      case "<": return .previousHistory
      case ">": return .nextHistory
      default: return nil
      }
    }
    switch event.keyCode {
    case 43: return .previousAdjacent
    case 45: return .nextAdjacent
    case 123: return .seekBackward
    case 124: return .seekForward
    case 125: return .volumeUp
    case 126: return .volumeDown
    default: break
    }
    switch key {
    case "a": return .home
    case "b": return .player
    case "g": return .zoom
    case "s": return .compact
    case "p": return .detached
    case "x": return .info
    case "c": return .comments
    case "v": return .share
    case "<": return .previousAdjacent
    case ">": return .nextAdjacent
    case "[": return .previousAdjacent
    case "]": return .nextAdjacent
    case "q": return .like
    case "w": return .coin
    case "e": return .favorite
    case "r": return .triple
    case " ": return .playPause
    case "\u{f700}": return .volumeUp
    case "\u{f701}": return .volumeDown
    case "\u{f702}": return .seekForward
    case "\u{f703}": return .seekBackward
    case "\u{1b}": return .exitFullScreen
    case "f": return .fullScreen
    case "\r", "\u{3}": return .composeDanmaku
    case "d": return .toggleDanmaku
    case "m": return .mute
    default: return nil
    }
  }
}

enum PlaybackKeyboardInput {
  @MainActor static func blocksShortcut(_ responder: NSResponder?) -> Bool {
    guard let editor = responder as? NSTextView else { return false }
    return editor.isEditable || editor.hasMarkedText()
  }

  /// Space is the global play/pause shortcut, but a focused control (including SwiftUI's key-view
  /// proxy) can also act on it. Drop focus before the router handles the key so playback toggles once.
  @MainActor static func resignFocusForPlayPause(in window: NSWindow?) {
    guard let window, let responder = window.firstResponder, !blocksShortcut(responder) else { return }
    window.makeFirstResponder(nil)
  }

  /// A window that lost key status keeps its field editor as first responder, and re-keying it
  /// resurrects that focus — the shortcut's own character even leaks into the field when the
  /// re-key happens inside key handling (A returning home typed into the search box). Drop the
  /// stale editor before bringing a window back, so returning lands on the window itself.
  @MainActor static func resignStaleTextFocus(in window: NSWindow?) {
    guard let window, blocksShortcut(window.firstResponder) else { return }
    window.makeFirstResponder(nil)
  }

  /// Clicking outside a focused text field releases its focus — in the clicked window, and just
  /// before a click hands it key status (whose stale editor would otherwise resurrect). A click
  /// inside the field keeps it for caret placement and selection; popovers and sheets carry no
  /// editable first responder of their own, so their clicks never match.
  @MainActor static func resignFocusForOutsideClick(_ event: NSEvent) {
    guard let window = event.window, blocksShortcut(window.firstResponder),
      let editor = window.firstResponder as? NSTextView else { return }
    let region = clickKeepRegion(of: editor)
    if region.convert(region.bounds, to: nil).contains(event.locationInWindow) { return }
    window.makeFirstResponder(nil)
  }

  /// Whether the keyboard router may act on the key window: only the app's own content windows
  /// (main, player surfaces, mini panel). Sheets, alerts, popovers and auxiliary windows keep
  /// their native keys — Esc on a favorites sheet cancels the sheet instead of exiting playback.
  @MainActor static func routesKeys(to window: NSWindow, contentWindows: [NSWindow]) -> Bool {
    contentWindows.contains { $0 === window }
  }

  /// The editable region a click should keep: the field editor, widened to its enclosing field
  /// control (SwiftUI text fields wrap the editor in bezel padding the editor frame misses).
  @MainActor private static func clickKeepRegion(of editor: NSTextView) -> NSView {
    var view = editor.superview
    while let candidate = view {
      if candidate is NSTextField || String(describing: type(of: candidate)).contains("TextField") {
        return candidate
      }
      view = candidate.superview
    }
    return editor
  }
}

@MainActor final class PlaybackKeyboardRouter {
  private weak var delegate: AppDelegate?
  private var downMonitor: Any?
  private var upMonitor: Any?
  private var clickMonitor: Any?
  private var resignObserver: NotificationCenter.ObservationToken?
  private var holdTask: Task<Void, Never>?
  private var shareTask: Task<Void, Never>?
  private var heldAction: PlaybackShortcut?
  private var holdFired = false
  /// Keys whose key-down the router swallowed. Their key-up must be swallowed too: a focused
  /// button would otherwise act on Space after the player already handled it.
  private var consumedKeyCodes: Set<UInt16> = []
  private var lastShare = Date.distantPast
  private let shareInterval: TimeInterval = 0.32

  init(delegate: AppDelegate) { self.delegate = delegate }

  /// A local monitor consumes an event by returning nil. Optional chaining flattens that nil:
  /// `self?.keyDown(event) ?? event` would substitute the event back and deliver it to AppKit,
  /// which then beeps for any key it cannot match. Route through here so a nil stays a nil.
  static func monitor(_ event: NSEvent, through route: (NSEvent) -> NSEvent?) -> NSEvent? {
    route(event)
  }

  func install() {
    guard downMonitor == nil else { return }
    for window in NSApp.windows { KeyBeepSuppressor.adopt(window) }
    downMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return Self.monitor(event, through: self.keyDown)
    }
    upMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
      guard let self else { return event }
      return Self.monitor(event, through: self.keyUp)
    }
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
      PlaybackKeyboardInput.resignFocusForOutsideClick(event)
      return event
    }
    resignObserver = NotificationCenter.default.addObserver(for: NSWindow.DidResignKeyMessage.self) {
      [weak self] _ in
      self?.cancelHold()
      // Consumed key codes are kept: returning to another window (e.g. 「首页」) must still
      // swallow the key-up, or the new first responder types the character.
    }
  }

  func shutdown() {
    cancelHold()
    consumedKeyCodes.removeAll()
    shareTask?.cancel(); shareTask = nil
    if let downMonitor { NSEvent.removeMonitor(downMonitor) }
    if let upMonitor { NSEvent.removeMonitor(upMonitor) }
    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    downMonitor = nil; upMonitor = nil; clickMonitor = nil; resignObserver = nil
  }

  private func keyDown(_ event: NSEvent) -> NSEvent? {
    guard let delegate,
      let key = NSApp.keyWindow ?? event.window ?? NSApp.modalWindow
    else { return event }
    // Every key window — main, settings, sheet, popover, alert — ends its responder chain with a
    // silent sink, so a key no control handles never reaches AppKit's system alert sound.
    KeyBeepSuppressor.adopt(key)
    // An NSAlert's accessory text field interprets Escape as `cancel:` and beeps when the alert's
    // responder chain has no answer. Dropping the field editor lets the alert's own cancel button
    // handle Escape normally, without the alert sound.
    if event.keyCode == 53, let modal = NSApp.modalWindow, modal === key {
      modal.makeFirstResponder(nil)
    }
    // Sheets, alerts and popovers own the keyboard: Esc there cancels the dialog. Without this
    // guard the router matched Esc as 退出播放 and closed the whole standalone window under a
    // favorites sheet.
    guard PlaybackKeyboardInput.routesKeys(to: key, contentWindows: delegate.model.contentWindows) else {
      // A dialog text field turns Escape into a command its window cannot answer and beeps;
      // dropping the field editor lets the dialog's own cancel path answer it instead.
      if event.keyCode == 53, PlaybackKeyboardInput.blocksShortcut(key.firstResponder) {
        key.makeFirstResponder(nil)
      }
      // An unavailable menu shortcut beeps in an auxiliary window just as it does on a page.
      return delegate.consumesUnavailableMenuShortcut(event) ? nil : event
    }
    if PlaybackKeyboardInput.blocksShortcut(key.firstResponder) {
      guard event.keyCode == 53 else { return event }
      key.makeFirstResponder(nil)
      return nil
    }
    if heldAction != nil && !event.isARepeat { cancelHold() }
    guard let action = PlaybackShortcut.match(event) else {
      // A key that acts nowhere on the playback page would reach the window and beep;
      // the page consumes its own bare keys and unavailable menu shortcuts instead.
      guard delegate.consumesUnhandledKey(event) else { return event }
      consumedKeyCodes.insert(event.keyCode)
      return nil
    }
    // A focused button acts on Space too; let the router be the only one that toggles playback.
    consumedKeyCodes.insert(event.keyCode)
    if action == .playPause {
      PlaybackKeyboardInput.resignFocusForPlayPause(in: event.window ?? NSApp.keyWindow)
    }
    // Recognized playback keys stay consumed when unavailable, so AppKit does not beep.
    guard delegate.canPerformShortcut(action, in: event.window ?? NSApp.keyWindow) else { return nil }
    switch action {
    case .like, .triple:
      if !event.isARepeat { beginHold(action, delay: 0.45) }
      return nil
    case .seekForward:
      if !event.isARepeat {
        delegate.performShortcut(.seekForward)
        beginHold(.seekForward, delay: 0.35)
      }
      return nil
    default:
      if action == .share {
        guard !event.isARepeat else { return nil }
        shareTask?.cancel()
        let now = Date()
        let doubleTap = now.timeIntervalSince(lastShare) < shareInterval
        lastShare = now
        if doubleTap {
          delegate.performShortcut(.copyShareLink)
        } else {
          shareTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(self?.shareInterval ?? 0.32))
            guard !Task.isCancelled else { return }
            self?.delegate?.performShortcut(.share)
            self?.shareTask = nil
          }
        }
        return nil
      }
      if !event.isARepeat { delegate.performShortcut(action) }
      return nil
    }
  }

  private func keyUp(_ event: NSEvent) -> NSEvent? {
    let consumed = consumedKeyCodes.remove(event.keyCode) != nil
    if let action = heldAction, action.matchesKeyUp(event) {
      let shouldLike = action == .like && !holdFired
      cancelHold()
      if shouldLike { delegate?.performShortcut(.like) }
    }
    return consumed ? nil : event
  }

  private func beginHold(_ action: PlaybackShortcut, delay: TimeInterval) {
    holdTask?.cancel()
    heldAction = action; holdFired = false
    holdTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, self.heldAction == action, !Task.isCancelled else { return }
      self.holdFired = true
      if action == .seekForward {
        self.delegate?.beginShortcutSeekHold()
      } else {
        self.delegate?.performShortcut(.triple)
      }
    }
  }

  private func cancelHold() {
    holdTask?.cancel(); holdTask = nil
    if heldAction == .seekForward { delegate?.endShortcutSeekHold() }
    heldAction = nil; holdFired = false
  }
}

extension PlaybackShortcut {
  func matchesKeyUp(_ event: NSEvent) -> Bool {
    if self == .seekForward { return event.keyCode == 124 }
    if self == .like { return event.charactersIgnoringModifiers?.lowercased() == "q" }
    if self == .triple { return event.charactersIgnoringModifiers?.lowercased() == "r" }
    return false
  }
}
