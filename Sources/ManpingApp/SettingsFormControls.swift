import ManpingCore
import SwiftUI

// 设置窗口表单控件的唯一来源：下拉、数字、安全输入和状态提示都走这里，
// 不再混用系统 Picker / roundedBorder / Stepper，保证各行的高度、圆角、
// 聚焦描边与禁用态一致（docs/DesignSystem.md §10）。

enum SettingsForm {
  /// 卡片行内控件的统一高度，与 `Theme.compactControlHeight` 对齐。
  static let fieldHeight: CGFloat = Theme.compactControlHeight
  /// 下拉选择器的统一宽度：保证同一列左边缘对齐，并容得下「硬件解码（VideoToolbox）」
  /// 这类较长的选项。
  static let choiceWidth: CGFloat = 220
  /// 文本输入框的统一宽度。
  static let textWidth: CGFloat = 260
}

// MARK: - 下拉选择

/// 统一下拉选择器：字段底、右侧上下箭头、选中项左对齐；菜单项带勾选标记。
struct SettingsMenuPicker<Value: Hashable>: View {
  let options: [(value: Value, title: String)]
  @Binding var selection: Value
  var width: CGFloat? = SettingsForm.choiceWidth
  var height: CGFloat = SettingsForm.fieldHeight
  var help: String? = nil
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled

  private var currentTitle: String {
    options.first { $0.value == selection }?.title ?? ""
  }

  var body: some View {
    Menu {
      ForEach(options.indices, id: \.self) { index in
        let option = options[index]
        Button {
          selection = option.value
        } label: {
          if option.value == selection {
            Label(option.title, systemImage: "checkmark")
          } else {
            Text(option.title)
          }
        }
      }
    } label: {
      HStack(spacing: 6) {
        Text(currentTitle)
          .font(Theme.Font.body)
          .lineLimit(1)
          .truncationMode(.tail)
        if width != nil { Spacer(minLength: 0) }
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(isEnabled ? Theme.tertiaryText(scheme) : Theme.disabledText(scheme))
      }
      .padding(.horizontal, 9)
      .frame(width: width, height: height, alignment: .leading)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(SettingsMenuButtonStyle())
    .help(help ?? currentTitle)
    .accessibilityLabel(help ?? currentTitle)
    .accessibilityValue(currentTitle)
  }
}

private struct SettingsMenuButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    SettingsMenuButtonBody(configuration: configuration)
  }
}

private struct SettingsMenuButtonBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovering = false

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
  }

  var body: some View {
    configuration.label
      .foregroundStyle(isEnabled ? Theme.text(scheme) : Theme.disabledText(scheme))
      .background(shape.fill(fill))
      .overlay(shape.strokeBorder(Theme.separator(scheme), lineWidth: 0.5))
      .contentShape(shape)
      .onHover { value in withAnimation(Theme.hoverAnimation) { hovering = value && isEnabled } }
      .animation(Theme.hoverAnimation, value: configuration.isPressed)
  }

  private var fill: Color {
    guard isEnabled else { return Theme.fill(scheme).opacity(0.6) }
    if configuration.isPressed { return Theme.fillPressed(scheme) }
    if hovering { return Theme.fillHover(scheme) }
    return Theme.fill(scheme)
  }
}

// MARK: - 数字输入

/// 数字设置：左侧输入、内联单位、右侧紧凑上下步进。失焦或回车时校验并限制到范围，
/// 非法输入恢复为当前值；步进结果始终落在范围与步长上。
struct SettingsNumberField: View {
  let title: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  let step: Double
  let unit: NumberUnit
  @Environment(\.colorScheme) private var scheme
  @State private var draft: String
  @FocusState private var focused: Bool

  init(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: NumberUnit) {
    self.title = title
    self._value = value
    self.range = range
    self.step = step
    self.unit = unit
    self._draft = State(initialValue: Self.format(value.wrappedValue, unit: unit))
  }

  var body: some View {
    HStack(spacing: 5) {
      TextField("", text: $draft)
        .textFieldStyle(AppTextFieldStyle(height: SettingsForm.fieldHeight))
        .multilineTextAlignment(.trailing)
        .monospacedDigit()
        .frame(width: 62)
        .focused($focused)
        .onSubmit(commit)
        .accessibilityLabel(title)
        .accessibilityValue(displayValue)
      if !unit.symbol.isEmpty {
        Text(unit.symbol)
          .font(Theme.Font.caption)
          .foregroundStyle(Theme.secondaryText(scheme))
          .monospacedDigit()
          .fixedSize()
      }
      VStack(spacing: 1) {
        stepButton(symbol: "chevron.up", delta: step, help: "增加")
        stepButton(symbol: "chevron.down", delta: -step, help: "减少")
      }
    }
    .onChange(of: value) { _, new in draft = Self.format(new, unit: unit) }
    .onChange(of: focused) { _, now in if !now { commit() } }
    .help("范围 \(Self.format(range.lowerBound, unit: unit))–\(Self.format(range.upperBound, unit: unit))\(unit.symbol.isEmpty ? "" : " \(unit.symbol)")")
  }

  private var displayValue: String {
    Self.format(value, unit: unit) + (unit.symbol.isEmpty ? "" : " " + unit.symbol)
  }

  private func stepButton(symbol: String, delta: Double, help: String) -> some View {
    Button {
      commit()
      let current = value
      let steps = ((current + delta - range.lowerBound) / step).rounded()
      let next = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
      if abs(next - current) > 0.000_001 { value = next }
    } label: {
      Image(systemName: symbol).font(.system(size: 8, weight: .bold))
    }
    .buttonStyle(SettingsStepButtonStyle())
    .help(help)
    .accessibilityLabel(help + title)
    .disabled(!canStep(delta: delta))
  }

  private func canStep(delta: Double) -> Bool {
    delta > 0 ? value < range.upperBound - 0.000_001 : value > range.lowerBound + 0.000_001
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let parsed = Self.parse(trimmed), parsed.isFinite else {
      draft = Self.format(value, unit: unit)
      return
    }
    let clamped = min(range.upperBound, max(range.lowerBound, parsed))
    if abs(clamped - value) > 0.000_001 || clamped != parsed { value = clamped }
    draft = Self.format(value, unit: unit)
  }

  private static func format(_ number: Double, unit: NumberUnit) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = false
    formatter.minimumFractionDigits = unit.fractionDigits.lowerBound
    formatter.maximumFractionDigits = unit.fractionDigits.upperBound
    return formatter.string(from: NSNumber(value: number)) ?? String(number)
  }

  private static func parse(_ text: String) -> Double? {
    guard !text.isEmpty else { return nil }
    return Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "，", with: "."))
  }
}

private struct SettingsStepButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    SettingsStepButtonBody(configuration: configuration)
  }
}

private struct SettingsStepButtonBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovering = false

  var body: some View {
    configuration.label
      .frame(width: 20, height: 13)
      .foregroundStyle(isEnabled ? (hovering ? Theme.text(scheme) : Theme.secondaryText(scheme)) : Theme.disabledText(scheme).opacity(0.6))
      .background(
        hovering && isEnabled ? Theme.fillHover(scheme) : Color.clear,
        in: RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous))
      .contentShape(Rectangle())
      .onHover { value in withAnimation(Theme.hoverAnimation) { hovering = value && isEnabled } }
  }
}

// MARK: - 安全输入

/// 与 `AppTextFieldStyle` 同一外观的密码输入（SecureField 不接收 TextFieldStyle）。
struct SettingsSecureField: View {
  let prompt: String
  @Binding var text: String
  var height: CGFloat = SettingsForm.fieldHeight
  @Environment(\.colorScheme) private var scheme
  @FocusState private var focused: Bool

  var body: some View {
    SecureField(prompt, text: $text, prompt: Text(prompt))
      .textFieldStyle(.plain)
      .font(Theme.Font.body)
      .focused($focused)
      .padding(.horizontal, 10)
      .frame(height: height)
      .glassEffect(
        .regular.interactive().tint(Theme.card(scheme).opacity(0.24)),
        in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
          .strokeBorder(focused ? Theme.accent : .clear, lineWidth: focused ? 1 : 0))
      .animation(Theme.hoverAnimation, value: focused)
      .labelsHidden()
  }
}

// MARK: - 状态提示

/// 设置在卡片行下方的统一状态/错误行：图标 + 一句话，按语义着色。
struct SettingsStatusLine: View {
  enum Tone { case neutral, success, warning, danger }
  let message: String
  var tone: Tone = .neutral
  @Environment(\.colorScheme) private var scheme

  private var color: Color {
    switch tone {
    case .neutral: Theme.secondaryText(scheme)
    case .success: Theme.success(scheme)
    case .warning: Theme.warning(scheme)
    case .danger: Theme.danger(scheme)
    }
  }

  private var symbol: String {
    switch tone {
    case .neutral: "info.circle"
    case .success: "checkmark.circle.fill"
    case .warning, .danger: "exclamationmark.triangle.fill"
    }
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: symbol).font(.system(size: 11, weight: .medium))
      Text(message).font(Theme.Font.caption).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .foregroundStyle(color)
  }

  /// 按提示文案归类语气：失败或校验问题归为错误，完成/成功归为成功。
  static func tone(for message: String) -> Tone {
    if message.contains("失败") || message.contains("错误") || message.contains("未能")
      || message.contains("没能") || message.contains("请先") || message.contains("请填写")
      || message.contains("请选择") || message.contains("不正确") || message.contains("无效")
      || message.contains("不支持") {
      return .danger
    }
    let successWords = ["成功", "已导出", "已导入", "已清除", "已删除", "已保存", "已添加", "已创建", "已开始", "已生效", "已恢复"]
    if message.hasPrefix("已") || successWords.contains(where: { message.contains($0) }) { return .success }
    if message.contains("暂不可达") || message.contains("可能需要") { return .warning }
    return .neutral
  }
}
