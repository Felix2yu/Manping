import AppKit

/// Accelerates physical mouse-wheel pulses only. Trackpad gestures and momentum retain system behavior.
@MainActor final class M7ScrollAcceleration {
  private var monitor: Any?
  private var previousTime: TimeInterval = 0
  private var previousDirection: Double = 0
  private var burst = 0

  func setEnabled(_ enabled: Bool) {
    guard enabled != (monitor != nil) else { return }
    if !enabled {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil; burst = 0; return
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      guard let self, !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty,
        event.window != nil else { return event }
      // 先算出主导轴与倍率，确认脉冲非零、确需加速后才复制 CGEvent。
      // 原来零 delta 的事件也会 copy；并且无差别改写两个轴的 6 个字段，而物理滚轮
      // 只用其中一个轴，另一轴的读写（通常是 0）是纯开销。
      let vertical = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
      let delta = vertical ? event.scrollingDeltaY : event.scrollingDeltaX
      guard delta != 0 else { return event }
      let direction = delta > 0 ? 1.0 : -1.0
      if event.timestamp - previousTime < 0.2 && direction == previousDirection { burst = min(burst + 1, 8) }
      else { burst = 0 }
      previousTime = event.timestamp; previousDirection = direction
      let multiplier = 1.5 + Double(burst) * 0.15
      guard let cgEvent = event.cgEvent?.copy() else { return event }
      let fields: [CGEventField] = vertical
        ? [.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1]
        : [.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2]
      for field in fields {
        cgEvent.setIntegerValueField(field, value: Int64((Double(cgEvent.getIntegerValueField(field)) * multiplier).rounded()))
      }
      return NSEvent(cgEvent: cgEvent) ?? event
    }
  }

  func stop() { setEnabled(false) }
}
