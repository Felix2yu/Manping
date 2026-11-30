import ManpingCore
import SwiftUI

/// Player danmaku settings: 外观 (font size, opacity, speed, display area) and 屏蔽
/// (comment types, smart-shield level, keywords and `/regex/` rules).
/// Dragging previews on `player` only; releasing a slider writes the value through
/// `M7SettingsModel`, which persists it and re-applies it to the app's players. The sliders use
/// the settings window's ranges, and closing the panel commits only what was moved, so a value
/// the panel merely showed is never rewritten. The shield edits `DanmakuFilterStore`, the same
/// source as 设置 › 弹幕 › 屏蔽.
struct DanmakuSettingsPopover: View {
  @ObservedObject var settings: M7SettingsModel
  let player: PlayerModel
  /// 「更多弹幕设置…」: the danmaku settings in the app's settings.
  var openMore: (() -> Void)? = nil
  /// The power-saving note: 设置 › 播放 › 省电.
  var openPowerSettings: (() -> Void)? = nil
  @Environment(\.colorScheme) private var scheme
  @ObservedObject private var power = PowerState.shared
  @ObservedObject private var store = DanmakuFilterStore.shared
  @State private var fontSize: Double = 24
  @State private var opacity: Double = 1
  @State private var speed: Double = 1
  @State private var area: Double = 1
  /// The sliders the viewer moved since the panel opened.
  @State private var edits = MacSettingsEdits()
  @State private var page = ProcessInfo.processInfo.arguments.contains("--ui-danmaku-shield") ? Page.shield : Page.appearance
  enum Page: Hashable { case appearance, shield }

  /// Named speeds shown as tick labels under the speed slider (seconds a scrolling comment
  /// takes to cross the screen; the timeline's base is 8 s, so the multiplier is `8 / seconds`).
  /// They only label the scale: any stored multiplier in the settings range stays as it is.
  static let speedMarks: [(seconds: Double, title: String)] = [
    (12, "很慢"), (10, "慢"), (8, "适中"), (6.5, "快"), (5, "很快"),
  ]
  static let baseDuration = 8.0
  private static func range(_ key: MacSettingKey) -> (range: ClosedRange<Double>, step: Double) {
    MacSettingsCatalog.descriptor(key).numberRange ?? (0...1, 0.1)
  }

  #if DEBUG
  /// `--ui-danmaku-panel`: opens the popover on launch for screenshot checks (live data only).
  static let debugOpen = ProcessInfo.processInfo.arguments.contains("--ui-danmaku-panel")
  #else
  static let debugOpen = false
  #endif
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("弹幕设置").font(Theme.Font.headline).foregroundStyle(Theme.text(scheme))
        Spacer()
        SegmentedTabs(options: [(Page.appearance, "外观"), (Page.shield, store.filter.rules.isEmpty ? "屏蔽" : "屏蔽 \(store.filter.rules.count)")], selection: $page)
      }
      switch page {
      case .appearance: appearance
      case .shield: DanmakuShieldEditor(style: .popover)
      }
      if let openMore {
        Hairline()
        Button("更多弹幕设置…", action: openMore).buttonStyle(AppButtonStyle(role: .plain, size: .small))
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(16)
    .frame(width: 280)
    .preferredColorScheme(.dark)
    .background(Theme.backdrop(.dark).opacity(0.96), in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
    }
    .onAppear {
      load()
      // AppKit focuses the first text field of a new popover; nobody opens this to type.
      DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
    }
    // Keyboard and accessibility adjustments don't report an editing end; persist on close,
    // but only the sliders that were actually moved.
    .onDisappear {
      for change in edits.changes(from: settings.values) { commit(change.key, change.value) }
      edits.removeAll()
    }
    #if DEBUG
    // README demo: previews only, nothing is saved.
    .modifier(DemoDanmakuAppearance { size, area in
      if let area { self.area = area; player.setDanmakuArea(area) }
      if let size { fontSize = size; preview(.danmakuFontSize, .number(size)) }
    })
    #endif
  }

  private var appearance: some View {
    VStack(alignment: .leading, spacing: 14) {
      let font = Self.range(.danmakuFontSize), alpha = Self.range(.danmakuOpacity), pace = Self.range(.danmakuSpeed)
      sliderRow("字号", value: "\(Int(fontSize.rounded()))", binding: $fontSize, range: font.range, step: font.step,
        key: .danmakuFontSize)
      sliderRow("不透明度", value: "\(Int((opacity * 100).rounded()))%", binding: $opacity, range: alpha.range, step: alpha.step,
        key: .danmakuOpacity)
      VStack(alignment: .leading, spacing: 2) {
        sliderRow("速度", value: Self.speedText(speed), binding: $speed, range: pace.range, step: pace.step, key: .danmakuSpeed)
        SpeedMarks(range: pace.range).frame(height: 12)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("显示区域").font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        SegmentedTabs(options: [(0.25, "四分之一"), (0.5, "半屏"), (1.0, "全屏")], selection: Binding(
          get: { area }, set: { area = $0; player.setDanmakuArea($0) }))
      }
      if let note = powerNote {
        Button { openPowerSettings?() } label: {
          Label(note, systemImage: "leaf").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(openPowerSettings == nil).help("省电设置…")
      }
    }
  }

  /// What power saving does to danmaku right now, following the effective level and the 省电
  /// switches; nil when it changes nothing here.
  private var powerNote: String? {
    let sixty = power.level >= .light && power.preferences.danmakuSixty
    let lines = power.constrained
    guard sixty || lines else { return nil }
    let conditions = power.conditions
    let reason = conditions.lowPowerMode ? "低电量模式" : conditions.thermalState >= 1 ? "机身较热"
      : conditions.onBattery ? "用电池时" : "省电中"
    let effect = sixty && lines ? "最高 60 帧、最多 40 条" : sixty ? "最高 60 帧" : "最多 40 条"
    return reason + "：弹幕暂以" + effect + "显示"
  }

  /// 「1.2×」, with the named speed when the value sits on one of the marks.
  private static func speedText(_ speed: Double) -> String {
    let value = String(format: "%.1f×", speed)
    guard let mark = speedMarks.first(where: { abs(baseDuration / $0.seconds - speed) < 0.02 }) else { return value }
    return "\(mark.title) · \(value)"
  }

  private func sliderRow(_ title: String, value: String, binding: Binding<Double>, range: ClosedRange<Double>,
    step: Double, key: MacSettingKey) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title).foregroundStyle(Theme.secondaryText(scheme))
        Spacer()
        Text(value).monospacedDigit().foregroundStyle(Theme.text(scheme))
      }.font(Theme.Font.caption)
      Slider(value: Binding(get: { binding.wrappedValue }, set: {
        binding.wrappedValue = $0; edits.record(key, .number($0)); preview(key, .number($0))
      }), in: range, step: step) { editing in
        if !editing, edits.changes(from: settings.values).contains(where: { $0.key == key }) {
          commit(key, .number(binding.wrappedValue))
        }
      }
      .controlSize(.small).tint(Theme.accent).accessibilityLabel(title).accessibilityValue(value)
      .demoAnchor("slider.\(title)")
    }
  }

  /// Shows the stored values as they are (the catalog already keeps them in range).
  private func load() {
    let values = settings.values
    fontSize = values.number(.danmakuFontSize)
    opacity = values.number(.danmakuOpacity)
    speed = values.number(.danmakuSpeed)
    area = player.danmakuArea
    edits.removeAll()
  }

  /// Live preview while dragging; nothing is written until the slider is released.
  private func preview(_ key: MacSettingKey, _ value: MacSettingValue) {
    var draft = settings.values
    guard draft.set(key, value, capabilities: settings.capabilities) else { return }
    player.applyDanmakuPreferences(draft)
  }

  private func commit(_ key: MacSettingKey, _ value: MacSettingValue) {
    guard settings.values[key] != value else { return }
    settings.set(key, value)
    // The settings path updates the main and PGC players; a live or detached player is
    // updated here directly.
    player.applyDanmakuPreferences(settings.values)
  }
}

/// 很慢 · 慢 · 适中 · 快 · 很快 under the speed slider, each at its multiplier's position.
private struct SpeedMarks: View {
  let range: ClosedRange<Double>
  @Environment(\.colorScheme) private var scheme
  /// The small slider's knob centre stays this far inside the track's ends.
  private let inset: CGFloat = 8
  var body: some View {
    GeometryReader { geometry in
      let span = range.upperBound - range.lowerBound
      ForEach(DanmakuSettingsPopover.speedMarks, id: \.seconds) { mark in
        let fraction = (DanmakuSettingsPopover.baseDuration / mark.seconds - range.lowerBound) / span
        Text(mark.title).font(.system(size: 9)).foregroundStyle(Theme.secondaryText(scheme)).fixedSize()
          .position(x: inset + (geometry.size.width - 2 * inset) * CGFloat(min(1, max(0, fraction))), y: geometry.size.height / 2)
      }
    }.accessibilityHidden(true)
  }
}
