import AppKit
import ObjectiveC

/// AppKit answers a key event that no responder handled with the system alert sound: the event
/// walks up the responder chain, and once it leaves the window without an owner `NSBeep()` fires.
/// SwiftUI presents sheets, popovers and alerts in private `NSWindow` subclasses that cannot be
/// subclassed, so silencing one window type at a time keeps missing the next surface. Every app
/// window instead gets this silent terminal responder as its `nextResponder`: keys the UI uses
/// (text editing, focus traversal, scrolling, key equivalents) were handled earlier in the chain,
/// and whatever falls through stops here quietly.
@MainActor final class KeyFallthroughSink: NSResponder {
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) {}
}

@MainActor enum KeyBeepSuppressor {
    private static var associationKey: UInt8 = 0

    /// Installs the silent terminal responder behind the window once. A real `nextResponder`
    /// (a window controller, for instance) stays in the chain immediately after it.
    static func adopt(_ window: NSWindow) {
        guard isEligible(window), !(window.nextResponder is KeyFallthroughSink) else { return }
        let sink = KeyFallthroughSink()
        sink.nextResponder = window.nextResponder
        objc_setAssociatedObject(window, &associationKey, sink, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        window.nextResponder = sink
    }

    /// System-owned panels, menus and overlay windows manage their own key handling; leave their
    /// responder chains alone. Everything the app presents — main, player, settings, sheets,
    /// popovers, alerts — qualifies.
    static func isEligible(_ window: NSWindow) -> Bool {
        if window is NSSavePanel || window is NSColorPanel || window is NSFontPanel { return false }
        let name = String(describing: type(of: window))
        return !["MenuWindow", "ToolTip", "TUI", "GlassEffect", "SPRounded"].contains { name.contains($0) }
    }
}
