import ManpingCore
import SwiftUI

/// The one danmaku shield editor. 设置 › 弹幕 › 屏蔽 and the player's danmaku panel both render
/// this view, so the two surfaces share one list, one source choice and one set of phrases
/// instead of the near-duplicates they had before.
///
/// Two sources are mutually exclusive: the built-in list the user edits here, or the list synced
/// from the signed-in account. The type / colour / smart-level switches sit above both and always
/// apply, because they describe what to hide rather than where a rule came from.
struct DanmakuShieldEditor: View {
  enum Style { case settings, popover }

  let style: Style

  @ObservedObject private var store = DanmakuFilterStore.shared
  @ObservedObject private var accountShield = DanmakuShieldSync.shared
  @Environment(\.colorScheme) private var scheme

  @State private var kind: DanmakuShieldRuleKind = .keyword
  @State private var draft = ""
  @State private var error: String?
  @State private var importNote: String?
  @State private var showsAccountList = false

  private var compact: Bool { style == .popover }

  var body: some View {
    Group {
      if compact { popoverBody } else { settingsBody }
    }
    .onChange(of: store.filter.source) { _, _ in
      error = nil
      importNote = nil
      showsAccountList = false
    }
  }

  // MARK: - 设置窗口（卡片行）

  @ViewBuilder private var settingsBody: some View {
    settingsRow("屏蔽来源", sourceDetail) { sourcePicker }

    typeToggle("隐藏滚动弹幕", .scrolling)
    typeToggle("隐藏顶部弹幕", .top)
    typeToggle("隐藏底部弹幕", .bottom)
    typeToggle("隐藏彩色弹幕", .colored)

    settingsRow("智能屏蔽", "等级越高，隐藏的低质量弹幕越多；直播弹幕不受影响。") {
      Picker("", selection: levelBinding) {
        Text("关闭").tag(0)
        ForEach(1...10, id: \.self) { Text("\($0) 级").tag($0) }
      }.labelsHidden()
    }

    if store.filter.source == .builtin {
      // This row needs the full width: a picker, a field and a button share one line.
      VStack(alignment: .leading, spacing: 6) {
        SettingLabel(title: "添加规则", detail: error ?? kind.prompt)
        addRow
      }
      .padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)

      VStack(alignment: .leading, spacing: 6) {
        Text(listSummary).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        ruleRows
      }
      .padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)

      if let note = accountHint {
        settingsRow("账号列表未启用", note) {
          Button("导入到内置列表…") { importFromAccount() }
        }
      }
    } else {
      accountPanel.padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func settingsRow<Control: View>(_ title: String, _ detail: String = "",
    @ViewBuilder control: () -> Control) -> some View {
    SettingsCardRow(title: title, detail: detail) { control() }
  }

  // MARK: - 播放器面板（紧凑）

  @ViewBuilder private var popoverBody: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        Text("屏蔽来源").font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        sourcePicker
        Text(sourceDetail).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("隐藏类型").font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        HStack(spacing: 6) {
          typeChip("滚动", .scrolling)
          typeChip("顶部", .top)
          typeChip("底部", .bottom)
          typeChip("彩色", .colored)
        }
      }

      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("智能屏蔽等级").foregroundStyle(Theme.secondaryText(scheme))
          Spacer()
          Text(store.filter.level == 0 ? "关" : "\(store.filter.level)").monospacedDigit()
            .foregroundStyle(Theme.text(scheme))
        }.font(Theme.Font.caption)
        Slider(value: Binding(get: { Double(store.filter.level) }, set: { store.apply(.level(Int($0.rounded()))) }),
          in: 0...10, step: 1)
          .controlSize(.small).tint(Theme.accent).accessibilityLabel("智能屏蔽等级")
      }

      if store.filter.source == .builtin {
        VStack(alignment: .leading, spacing: 6) {
          Text(listSummary).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          addRow
          if let error { InlineErrorText(message: error) }
          ruleRows
          if let note = accountHint {
            HStack(spacing: 6) {
              Text(note).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
              Button("导入") { importFromAccount() }.buttonStyle(.borderless).font(Theme.Font.caption)
            }
          }
        }
      } else {
        accountPanel
      }
    }
  }

  // MARK: - 组成部件

  private var sourcePicker: some View {
    SegmentedTabs(options: DanmakuShieldSource.allCases.map { ($0, $0.title) },
      selection: Binding(get: { store.filter.source }, set: { store.apply(.source($0)) }))
  }

  private var sourceDetail: String {
    switch store.filter.source {
    case .builtin: "使用下面这份自己维护的规则；账号列表不参与。"
    case .account: "使用哔哩哔哩账号同步的屏蔽列表；内置规则不参与。"
    }
  }

  private var levelBinding: Binding<Int> {
    Binding(get: { store.filter.level }, set: { store.apply(.level($0)) })
  }

  private var listSummary: String {
    let filter = store.filter
    let keywords = filter.count(of: .keyword), patterns = filter.count(of: .pattern)
    let users = filter.count(of: .userHash)
    guard keywords + patterns + users > 0 else { return "内置规则（0）" }
    return "内置规则（\(keywords) 关键词 · \(patterns) 正则 · \(users) 用户）"
  }

  private var addRow: some View {
    HStack(spacing: 6) {
      Picker("", selection: $kind) {
        ForEach(DanmakuShieldRuleKind.allCases, id: \.self) { Text($0.title).tag($0) }
      }.labelsHidden().frame(width: compact ? 74 : 86)
      TextField(kind.prompt, text: $draft, prompt: Text(kind.prompt)).labelsHidden()
        .textFieldStyle(AppTextFieldStyle(height: Theme.compactControlHeight))
        .frame(minWidth: compact ? 80 : 120)
        .onSubmit(addRule)
      Button("添加", action: addRule).buttonStyle(.bordered).controlSize(.small)
        .fixedSize()
        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
    }
  }

  @ViewBuilder private var ruleRows: some View {
    ShieldRuleRows(rules: store.filter.rules, compact: compact,
      toggle: { store.apply(.setRuleEnabled($0, $1)) },
      remove: { store.apply(.removeRule($0)) })
  }

  /// Shown while the built-in list is active but the account has rules that are doing nothing.
  /// Passive on purpose: no modal, no automatic switch.
  private var accountHint: String? {
    guard let shield = accountShield.shield, shield.count > 0 else { return nil }
    return "账号列表有 \(shield.count) 条规则，当前未生效。"
  }

  @ViewBuilder private var accountPanel: some View {
    if !accountShield.signedIn {
      Text("登录后可读取账号在哔哩哔哩的屏蔽列表。")
        .font(Theme.Font.caption).foregroundStyle(Theme.tertiaryText(scheme))
        .fixedSize(horizontal: false, vertical: true)
    } else {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          if accountShield.syncing { ProgressView().controlSize(.small) }
          else {
            Button("同步") { accountShield.sync() }.buttonStyle(.bordered).controlSize(.small)
              .help("从哔哩哔哩账号重新读取屏蔽词")
          }
          Spacer(minLength: 0)
          Button("导入到内置列表…") { importFromAccount() }.buttonStyle(.bordered).controlSize(.small)
            .disabled(accountShield.shield == nil)
        }
        Text(accountSummary).font(Theme.Font.caption2).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
        if let message = accountShield.message {
          Text(message).font(Theme.Font.caption2).foregroundStyle(Theme.secondaryText(scheme))
        }
        if let importNote {
          Text(importNote).font(Theme.Font.caption2).foregroundStyle(Theme.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        if let shield = accountShield.shield {
          AccountShieldList(shield: shield, expanded: $showsAccountList, compact: compact)
        }
      }
    }
  }

  private var accountSummary: String {
    guard let shield = accountShield.shield else { return "还没有同步。规则在哔哩哔哩网页或手机 App 中管理。" }
    let time = shield.syncedAt.formatted(date: .omitted, time: .shortened)
    var text = "关键词 \(shield.keywords.count) · 正则 \(shield.patterns.count) · 用户 \(shield.users.count)，\(time) 同步。"
    if shield.patterns.count > DanmakuShieldLimits.patternCap {
      text += " 超过 \(DanmakuShieldLimits.patternCap) 条的正则不会生效。"
    }
    return text
  }

  // MARK: - 动作

  private func typeToggle(_ title: String, _ type: DanmakuFilterEdit.CommentType) -> some View {
    settingsRow(title) {
      Toggle("", isOn: Binding(get: { store.filter.hides(type) }, set: { store.apply(.hide(type, $0)) }))
        .toggleStyle(.switch).controlSize(.small).labelsHidden()
    }
  }

  private func typeChip(_ title: String, _ type: DanmakuFilterEdit.CommentType) -> some View {
    let on = store.filter.hides(type)
    return Button { store.apply(.hide(type, !on)) } label: {
      Text(title).font(Theme.Font.caption).fontWeight(on ? .semibold : .regular)
        .foregroundStyle(on ? Theme.accentText(scheme) : Theme.secondaryText(scheme))
        .padding(.horizontal, 10).frame(height: 24)
        .background(on ? Theme.accent.opacity(0.18) : Theme.fill(scheme), in: Capsule())
    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
      .help(on ? "显示\(title)弹幕" : "隐藏\(title)弹幕")
  }

  private func addRule() {
    switch DanmakuShieldRule.validated(kind: kind, value: draft) {
    case .success(let rule):
      guard !store.filter.rules.contains(where: { $0.identity == rule.identity }) else {
        draft = ""; error = nil; return
      }
      guard store.filter.canAdd(rule) else {
        error = "\(kind.title)最多 \(DanmakuShieldLimits.cap(for: kind)) 条。"; return
      }
      store.apply(.addRule(rule))
      draft = ""; error = nil
    case .failure(let failure):
      error = failure.errorDescription
    }
  }

  private func importFromAccount() {
    guard let shield = accountShield.shield else { return }
    let plan = store.importAccountRules(shield)
    var parts: [String] = []
    if plan.added > 0 { parts.append("已导入 \(plan.added) 条") }
    if plan.alreadyPresent > 0 { parts.append("\(plan.alreadyPresent) 条已存在") }
    if plan.overQuota > 0 { parts.append("\(plan.overQuota) 条超出上限未导入") }
    importNote = parts.isEmpty ? "没有可导入的规则。" : parts.joined(separator: "，") + "。"
    if plan.added > 0 {
      FeedbackCenter.shared.success("已导入 \(plan.added) 条屏蔽规则")
    } else {
      FeedbackCenter.shared.failure("没有导入新规则")
    }
  }
}

// MARK: - 规则行

/// The built-in rules, one row each. Sized to its content up to a limit so a long list scrolls
/// instead of stretching the settings window or the popover.
private struct ShieldRuleRows: View {
  let rules: [DanmakuShieldRule]
  let compact: Bool
  let toggle: (UUID, Bool) -> Void
  let remove: (UUID) -> Void
  @Environment(\.colorScheme) private var scheme

  private var rowHeight: CGFloat { compact ? 22 : 24 }

  var body: some View {
    if rules.isEmpty {
      Text("还没有规则。")
        .font(Theme.Font.caption).foregroundStyle(Theme.tertiaryText(scheme))
        .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(rules) { rule in
            HStack(spacing: 6) {
              Toggle("", isOn: Binding(get: { rule.enabled }, set: { toggle(rule.id, $0) }))
                .labelsHidden().toggleStyle(.checkbox).controlSize(.mini)
                .help(rule.enabled ? "停用这条" : "启用这条")
                .accessibilityLabel(rule.enabled ? "停用规则" : "启用规则")
              Text(rule.kind.title).font(.system(size: 9, weight: .medium))
                .foregroundStyle(Theme.tertiaryText(scheme)).frame(width: compact ? 22 : 28, alignment: .leading)
              Text(rule.kind == .pattern ? "/\(rule.value)/" : rule.value)
                .font(Theme.Font.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(rule.enabled ? Theme.text(scheme) : Theme.tertiaryText(scheme))
              if !rule.note.isEmpty {
                Text(rule.note).font(.system(size: 9)).foregroundStyle(Theme.danger(scheme)).lineLimit(1)
              }
              Spacer(minLength: 0)
              Button { remove(rule.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
              }.buttonStyle(.borderless).foregroundStyle(Theme.tertiaryText(scheme))
                .help("移除「\(rule.value)」")
            }
            .padding(.horizontal, 8)
            .frame(height: rowHeight)
          }
        }
        .padding(.vertical, 3)
      }
      .frame(height: min(compact ? 154 : 220, CGFloat(rules.count) * rowHeight + 8))
      .background(Theme.fill(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
    }
  }
}

// MARK: - 账号列表（只读）

/// What Bilibili had, including the entries this build could not apply, so 「不知道同步了什么」
/// has an answer. Read-only: edits stay on Bilibili, or get copied by 导入.
private struct AccountShieldList: View {
  let shield: DanmakuAccountShield
  @Binding var expanded: Bool
  let compact: Bool
  @Environment(\.colorScheme) private var scheme

  private var entries: [(kind: String, value: String, note: String)] {
    var rows: [(String, String, String)] = []
    rows += shield.keywords.map { ("关键词", $0, "") }
    rows += shield.patterns.map { ("正则", $0, "") }
    rows += shield.users.map { ("用户", $0, "") }
    rows += shield.rejected.map { ("未采用", $0.value, $0.reason) }
    return rows
  }

  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 4) {
        if entries.isEmpty {
          Text("账号上没有规则。").font(Theme.Font.caption).foregroundStyle(Theme.tertiaryText(scheme))
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
              ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 6) {
                  Text(entry.kind).font(.system(size: 9, weight: .medium))
                    .foregroundStyle(entry.note.isEmpty ? Theme.tertiaryText(scheme) : Theme.danger(scheme))
                    .frame(width: compact ? 30 : 40, alignment: .leading)
                  Text(entry.value).font(Theme.Font.caption.monospaced())
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text(scheme))
                  if !entry.note.isEmpty {
                    Text(entry.note).font(.system(size: 9)).foregroundStyle(Theme.danger(scheme))
                  }
                  Spacer(minLength: 0)
                }.padding(.horizontal, 8).frame(height: compact ? 20 : 22)
              }
            }.padding(.vertical, 3)
          }
          .frame(height: min(compact ? 132 : 180, CGFloat(entries.count) * 22 + 8))
          .background(Theme.fill(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        }
        if !shield.unsupportedTypes.isEmpty {
          Text("不支持的规则类型 \(shield.unsupportedTypes.map(String.init).joined(separator: "、"))，这些条目不会生效。")
            .font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.top, 4)
    } label: {
      Text("查看内容（\(entries.count) 条）").font(Theme.Font.caption)
    }
  }
}
