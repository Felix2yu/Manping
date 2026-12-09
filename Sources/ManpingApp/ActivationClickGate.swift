import AppKit

/// A click on an inactive window is delivered to the control under the pointer at the same time
/// AppKit makes that window key. Clicking the main window to come back from 独立窗口 playback
/// would therefore also play whichever video card sits under the cursor. This gate snapshots, at
/// mouse-down (before AppKit activates anything), whether the click landed on an app content
/// window that was not key yet. Play actions read that decision on mouse-up, so the first click
/// only brings the window forward and a second, already-active click actually plays.
@MainActor
enum ActivationClickGate {
  /// How long the mouse-down decision stays valid. A click that never reached a play control
  /// must not suppress an unrelated, automatic playback minutes later.
  private static let decisionLifetime: TimeInterval = 2

  /// The pure part of the decision, kept value-based so it is testable without a running app.
  struct ClickContext {
    var clickedWindowNumber: Int?
    var keyWindowNumber: Int?
    var clickedIsContentWindow: Bool

    /// Only a click on an inactive content window is an activation click. Menu, popover and
    /// sheet clicks (also backed by a window) must never suppress playback.
    var shouldSuppressPlay: Bool {
      guard let clicked = clickedWindowNumber, let key = keyWindowNumber, clicked != key else {
        return false
      }
      return clickedIsContentWindow
    }
  }

  /// Deadline until which a play action belongs to an activation click; 0 means none.
  private static var suppressUntil: TimeInterval = 0

  private static var monitor: Any?
  private static var isContentWindow: (@MainActor (NSWindow) -> Bool)?

  /// Installs the mouse/key monitor. `isContentWindow` keeps clicks whose window is not part of
  /// the browsing UI from being mistaken for a window activation.
  static func install(isContentWindow: @escaping @MainActor (NSWindow) -> Bool) {
    guard monitor == nil else { return }
    Self.isContentWindow = isContentWindow
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]
    ) { event in
      handle(event)
      return event
    }
  }

  static func shutdown() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    isContentWindow = nil
    suppressUntil = 0
  }

  private static func handle(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      guard let window = event.window, let isContentWindow else {
        suppressUntil = 0
        return
      }
      let context = ClickContext(
        clickedWindowNumber: window.windowNumber,
        keyWindowNumber: NSApp.keyWindow?.windowNumber,
        clickedIsContentWindow: isContentWindow(window))
      suppressUntil = context.shouldSuppressPlay
        ? event.timestamp + decisionLifetime : 0
    case .leftMouseUp:
      // The card action fires from the mouse-up event after this monitor has returned it, so
      // clear on the next turn of the run loop — once that action has read the decision. Without
      // this, a click that activated the window but hit no card could suppress the next video.
      let decision = suppressUntil
      guard decision > 0 else { return }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard Self.suppressUntil == decision else { return }
          Self.suppressUntil = 0
        }
      }
    case .rightMouseDown, .keyDown:
      // A different interaction ends this click's validity.
      suppressUntil = 0
    default:
      break
    }
  }

  /// Pure time check used by `allowsPlay()`.
  static func isSuppressed(now: TimeInterval, until: TimeInterval) -> Bool { now < until }

  /// Whether a play action fired now may start playback. The decision is consumed on read: the
  /// mouse-down that produced it belongs to this one click, never to a later automatic open.
  static func allowsPlay(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    let allowed = !Self.isSuppressed(now: now, until: suppressUntil)
    suppressUntil = 0
    return allowed
  }
}
