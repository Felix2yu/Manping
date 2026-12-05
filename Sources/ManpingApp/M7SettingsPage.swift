import AppKit
import ManpingCore
import SwiftUI

// The settings window (⌘,): a glass sidebar with expandable categories and a scrollable column of
// card sections, built from `MacSettingsCatalog` and `MacSettingsNavigation`. The information
// architecture follows IINA's new Settings window: search and the whole subsection map stay visible,
// while related controls sit together in cards instead of native grouped forms.

extension MacSettingGroup {
  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .interface: "paintpalette"
    case .playback: "play.rectangle"
    case .danmaku: "text.bubble"
    case .live: "dot.radiowaves.left.and.right"
    case .network: "network"
    case .controls: "switch.2"
    case .download: "arrow.down.circle"
    case .notifications: "bell.badge"
    case .privacy: "hand.raised"
    case .ai: "sparkles"
    case .advanced: "slider.horizontal.3"
    }
  }
}

/// Sidebar pages that are not plain cards. Their parent categories decide where the page sits
/// in the expanded navigation tree.
enum SettingsPage: Hashable {
  /// 控制 › 播放控制条: style, behavior and the drag-and-drop toolbar editor.
  case playerBar
  /// 首页推荐的一级/二级分区与 UP 主过滤规则。
  case recommendationFilters
  /// 目录式 iCloud 同步，位于通用分组。
  case sync
  /// 非敏感偏好的版本化 JSON 备份，位于高级分组。
  case settingsBackup
  /// 致谢, below the categories.
  case acknowledgements

  var parentGroup: MacSettingGroup? {
    switch self {
    case .playerBar: .controls
    case .recommendationFilters: .general
    case .sync: .general
    case .settingsBackup: .advanced
    case .acknowledgements: nil
    }
  }

  var title: String {
    switch self {
    case .playerBar: "播放控制条"
    case .recommendationFilters: "推荐过滤"
    case .sync: "iCloud 同步"
    case .settingsBackup: "设置备份"
    case .acknowledgements: "致谢"
    }
  }
}

/// A sidebar subsection: either a card inside a category or a dedicated page.
private enum SettingsSubsection: Hashable {
  case card(MacSettingGroup, String)
  case page(SettingsPage)

  var id: String {
    switch self {
    case .card(let group, let title): "card.\(group.rawValue).\(title)"
    case .page(let page): "page.\(page.title)"
    }
  }

  var title: String {
    switch self {
    case .card(_, let title): title
    case .page(let page): page.title
    }
  }
}

/// Where a search hit takes the user.
enum SettingsDestination: Hashable {
  case card(MacSettingGroup, String)
  case page(SettingsPage)
}

struct SettingsSearchResult: Identifiable, Hashable {
  let id: String
  let title: String
  let detail: String
  let context: String
  let destination: SettingsDestination
}

final class SettingsSelection: ObservableObject {
  @Published var group: MacSettingGroup = .general {
    didSet {
      page = nil
      section = nil
    }
  }
  @Published var page: SettingsPage?
  /// The subsection scrolled into view inside the current category.
  @Published var section: String?
  @Published var query = ""
  /// Bumped on every navigation so clicking the same subsection again still scrolls back to it.
  @Published var navigationRevision = 0

  func select(group: MacSettingGroup, section: String? = nil) {
    if self.group != group { self.group = group }
    page = nil
    self.section = section
    navigationRevision += 1
  }

  func select(_ page: SettingsPage) {
    if let group = page.parentGroup, self.group != group { self.group = group }
    self.page = page
    section = nil
    navigationRevision += 1
  }

  func navigate(_ destination: SettingsDestination) {
    switch destination {
    case .card(let group, let title): select(group: group, section: title)
    case .page(let page): select(page)
    }
    query = ""
  }
}

/// Owns the one settings window. AppKit-hosted like the main window, so ⌘, works the same way
/// with the app's own `NSApplication` lifecycle; the frame is remembered between launches.
@MainActor final class SettingsWindowController: NSObject {
  static let shared = SettingsWindowController()
  private(set) var window: NSWindow?
  private let selection = SettingsSelection()
  /// `--ui-theme` for screenshot checks; nil follows the app's theme.
  var diagnosticTheme: AppTheme?

  func show(model: AppModel, group: MacSettingGroup? = nil, page: SettingsPage? = nil) {
    if let page { selection.select(page) }
    else if let group { selection.select(group: group) }
    selection.query = ""
    let window = self.window ?? makeWindow(model: model)
    self.window = window
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    // Nobody opens settings to type; do not focus the first number field.
    DispatchQueue.main.async { window.makeFirstResponder(nil) }
  }

  func close() { window?.close() }

  private func makeWindow(model: AppModel) -> NSWindow {
    let root = SettingsView(model: model, settings: model.settingsModel, selection: selection, diagnosticTheme: diagnosticTheme)
      .persistentAppStorage()
    let hosting = NSHostingController(rootView: root)
    hosting.sizingOptions = []
    let window = NSWindow(contentViewController: hosting)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.title = "设置"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    // An empty unified toolbar lowers the window buttons into the sidebar panel, as in the main window.
    window.toolbar = NSToolbar(identifier: "SettingsToolbar")
    window.toolbarStyle = .unified
    window.titlebarSeparatorStyle = .none
    window.minSize = NSSize(width: 760, height: 560)
    window.setContentSize(NSSize(width: 760, height: 560))
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.center()
    if !DebugUIFixtures.usesLiveSceneMemory { window.setFrameAutosaveName("SettingsWindow") }
    return window
  }
}

struct SettingsView: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var selection: SettingsSelection
  @ObservedObject private var palette = ThemePalette.shared
  var diagnosticTheme: AppTheme?
  var body: some View {
    SettingsLayout(model: model, settings: settings, selection: selection)
      .preferredColorScheme(diagnosticTheme?.colorScheme ?? model.theme.colorScheme)
      .tint(palette.accent)
      .onAppear { settings.reload() }
      .alert("出了点问题", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
        Button("确定") { model.error = nil }
      } message: { Text(model.error ?? "") }
      .alert("截图完成", isPresented: Binding(get: { model.screenshotNotice != nil }, set: { if !$0 { model.screenshotNotice = nil } })) {
        Button("好") { model.screenshotNotice = nil }
      } message: { Text(model.screenshotNotice ?? "") }
  }
}

/// IINA-style shell: the search field and the full subsection map are always visible on the left;
/// the right pane keeps one group title and shows every card at once, scrolling to the subsection
/// chosen in the sidebar.
private struct SettingsLayout: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var selection: SettingsSelection
  @Environment(\.colorScheme) private var scheme

  private var isSearching: Bool {
    !selection.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    HStack(spacing: 0) {
      SettingsSidebar(model: model, settings: settings, selection: selection)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .floatingGlassSurface()
        .padding([.leading, .top, .bottom], Theme.panelInset)

      VStack(alignment: .leading, spacing: 0) {
        Text(isSearching ? "搜索结果" : title)
          .font(Theme.Font.title).foregroundStyle(Theme.text(scheme))
          .padding(.horizontal, 28).frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: 52, alignment: .bottom).padding(.bottom, 4)
        Group {
          if isSearching {
            SettingsSearchView(results: SettingsSearch.results(for: selection.query)) { result in
              selection.navigate(result.destination)
            }
          } else {
            content
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Content scrolls under the transparent title bar; clip it to the space below the title.
        .clipped()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .top) { FeedbackToastHost() }
    }
    .background(GlassBackdrop())
    .ignoresSafeArea(.container, edges: .top)
  }

  @ViewBuilder private var content: some View {
    switch selection.page {
    case .acknowledgements:
      AcknowledgementsPage()
    case .playerBar:
      PlayerBarCustomizer(settings: settings)
    case .recommendationFilters:
      RecommendationFilterSettingsView(model: model)
    case .sync:
      SyncSettingsPage()
    case .settingsBackup:
      SettingsBackupPage(settings: settings)
    case nil:
      if selection.group == .ai {
        M8AISettingsView(model: model.aiSettings, focusSection: selection.section,
          focusRevision: selection.navigationRevision)
          .id(selection.group)
      } else {
        SettingsCategoryView(model: model, settings: settings, group: selection.group,
          focusSection: selection.section, focusRevision: selection.navigationRevision)
          .id(selection.group)
      }
    }
  }

  private var title: String {
    switch selection.page {
    case .acknowledgements: "致谢"
    case .playerBar: "播放控制条"
    case .recommendationFilters: "推荐过滤"
    case .sync: "iCloud 同步"
    case .settingsBackup: "设置备份"
    case nil: selection.group.rawValue
    }
  }
}

/// Left pane: a search field above a real two-level tree. Categories expand to their cards/pages;
/// selecting a category still shows all of its cards rather than hiding them behind a page.
private struct SettingsSidebar: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var selection: SettingsSelection
  @Environment(\.colorScheme) private var scheme
  @State private var expanded: Set<MacSettingGroup> = [.general]

  var body: some View {
    VStack(spacing: 6) {
      // Traffic lights sit in this empty strip when the title bar is transparent.
      Color.clear.frame(height: 36)
      searchField
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(MacSettingGroup.allCases, id: \.self) { group in
            categoryRow(group)
            if expanded.contains(group) {
              ForEach(MacSettingsNavigation.sectionTitles(for: group), id: \.self) { title in
                subsectionRow(group: group, title: title)
              }
            }
          }
          Spacer(minLength: 0)
          Divider().padding(.horizontal, 6)
          pageRow(.acknowledgements, symbol: "heart")
            .demoAnchor("settings.致谢")
            .padding(.bottom, 8)
        }
      }
      .scrollIndicators(.hidden)
      .onChange(of: selection.group) { _, group in
        _ = withAnimation(Theme.hoverAnimation) { expanded.insert(group) }
      }
    }
    .padding(.horizontal, 8)
    .foregroundStyle(Theme.text(scheme))
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.system(size: 12))
        .foregroundStyle(Theme.tertiaryText(scheme))
      TextField("搜索", text: $selection.query).textFieldStyle(.plain).font(Theme.Font.body)
      if !selection.query.isEmpty {
        Button { selection.query = "" } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 12))
            .foregroundStyle(Theme.tertiaryText(scheme))
        }.buttonStyle(.plain).help("清除搜索")
      }
    }
    .padding(.horizontal, 10).frame(height: 30)
    .background(Theme.fill(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
  }

  private func categoryRow(_ group: MacSettingGroup) -> some View {
    Button {
      if selection.group == group, selection.page == nil {
        withAnimation(Theme.hoverAnimation) {
          if expanded.contains(group) { expanded.remove(group) } else { expanded.insert(group) }
        }
      } else {
        selection.select(group: group)
        _ = withAnimation(Theme.hoverAnimation) { expanded.insert(group) }
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: group.symbol).font(.system(size: 12)).frame(width: 18)
        Text(group.rawValue).font(Theme.Font.body)
        Spacer(minLength: 0)
        Image(systemName: expanded.contains(group) ? "chevron.down" : "chevron.right")
          .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiaryText(scheme))
      }
      .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
    }
    .buttonStyle(SidebarRowStyle(selected: selection.page == nil && selection.group == group))
    .demoAnchor("settings.\(group.rawValue)")
  }

  private func subsectionRow(group: MacSettingGroup, title: String) -> some View {
    let item = subsection(group: group, title: title)
    let selected: Bool = {
      switch item {
      case .card(let cardGroup, let section):
        selection.page == nil && selection.group == cardGroup && selection.section == section
      case .page(let page): selection.page == page
      }
    }()
    return Button {
      switch item {
      case .card(let cardGroup, let section): selection.select(group: cardGroup, section: section)
      case .page(let page): selection.select(page)
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: subsectionSymbol(title)).font(.system(size: 11)).frame(width: 18)
        Text(title).font(Theme.Font.caption)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).padding(.leading, 20).frame(height: 26).contentShape(Rectangle())
    }
    .buttonStyle(SidebarRowStyle(selected: selected))
    .help(title)
    .demoAnchor(title == "iCloud 同步" ? "settings.同步" : "settings.\(title)")
  }

  private func pageRow(_ page: SettingsPage, symbol: String) -> some View {
    Button { selection.select(page) } label: {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
        Text(page.title).font(Theme.Font.body)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
    }
    .buttonStyle(SidebarRowStyle(selected: selection.page == page))
  }

  private func subsection(group: MacSettingGroup, title: String) -> SettingsSubsection {
    switch (group, title) {
    case (.general, "推荐过滤"): .page(.recommendationFilters)
    case (.general, "iCloud 同步"): .page(.sync)
    case (.controls, "播放控制条"): .page(.playerBar)
    default: .card(group, title)
    }
  }

  private func subsectionSymbol(_ title: String) -> String {
    switch title {
    case "行为": "arrow.right.circle"
    case "外观": "circle.lefthalf.filled"
    case "导航": "sidebar.left"
    case "搜索与滚动": "magnifyingglass"
    case "图片缓存": "photo"
    case "画质与音质": "photo.tv"
    case "画面与全屏": "rectangle.on.rectangle"
    case "进度与倍速": "clock"
    case "连续播放": "arrow.right.arrow.left"
    case "历史与续播": "bookmark"
    case "省电": "battery.100.bolt"
    case "显示与屏蔽": "hand.raised"
    case "纯享": "sparkles.rectangle.stack"
    case "画面特效": "wand.and.stars"
    case "送礼": "gift"
    case "节点优选": "server.rack"
    case "缓冲": "clock.badge.checkmark"
    case "代理": "network"
    case "播放控制条": "rectangle.bottomthird.inset.filled"
    case "下载": "arrow.down.to.line"
    case "截图": "camera"
    case "系统通知": "bell"
    case "呈现方式": "macwindow"
    case "观看数据": "book.circle"
    case "本机能力": "cpu"
    case "播放引擎 mpv": "waveform.path.ecg"
    case "缓存": "internaldrive"
    case "日志": "doc.text"
    case "备份与恢复": "arrow.up.arrow.down.circle"
    case "推荐过滤": "line.3.horizontal.decrease.circle"
    case "iCloud 同步": "icloud"
    case "预设": "square.stack.3d.down.right"
    case "默认发送的内容": "doc.text.magnifyingglass"
    case "对话与保存": "bubble.left.and.bubble.right"
    case "回答风格": "text.bubble"
    case "AI 服务": "sparkles"
    default: "circle"
    }
  }
}

/// Search index over the settings catalog plus the cards/pages that own no descriptor.
enum SettingsSearch {
  static func results(for rawQuery: String) -> [SettingsSearchResult] {
    let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return [] }
    func matches(_ strings: String...) -> Bool {
      strings.contains { $0.localizedCaseInsensitiveContains(query) }
    }
    var results: [SettingsSearchResult] = []
    for descriptor in MacSettingsCatalog.descriptors where !descriptor.hidden {
      guard matches(descriptor.title, descriptor.detail, descriptor.section, descriptor.group.rawValue) else { continue }
      results.append(SettingsSearchResult(
        id: "key.\(descriptor.key.rawValue)", title: descriptor.title,
        detail: descriptor.detail.isEmpty ? descriptor.section : descriptor.detail,
        context: "\(descriptor.group.rawValue) › \(descriptor.section)",
        destination: .card(descriptor.group, descriptor.section)))
    }
    for entry in entries where matches(entry.title, entry.detail, entry.context) {
      results.append(entry)
    }
    return results
  }

  private static let entries: [SettingsSearchResult] = [
    .init(id: "virtual.openMode", title: "打开视频时", detail: "在主窗口、全屏、小窗或独立窗口中开始播放。",
      context: "通用 › 行为", destination: .card(.general, "行为")),
    .init(id: "page.playerBar", title: "播放控制条", detail: "样式、自动隐藏、方向键与图标排序。",
      context: "控制", destination: .page(.playerBar)),
    .init(id: "page.filters", title: "推荐过滤", detail: "首页推荐的一级/二级分区与 UP 主过滤规则。",
      context: "通用", destination: .page(.recommendationFilters)),
    .init(id: "page.sync", title: "iCloud 同步", detail: "在多台 Mac 之间同步非敏感偏好。",
      context: "通用", destination: .page(.sync)),
    .init(id: "card.imageCache", title: "图片缓存", detail: "清除封面与头像缓存。",
      context: "用户界面 › 图片缓存", destination: .card(.interface, "图片缓存")),
    .init(id: "card.danmakuArea", title: "显示区域", detail: "滚动和顶部弹幕可以占用的画面高度。",
      context: "弹幕 › 外观", destination: .card(.danmaku, "外观")),
    .init(id: "card.proxy", title: "代理", detail: "HTTP、SOCKS5 与 Shadowsocks 代理，可应用并测试。",
      context: "网络 › 代理", destination: .card(.network, "代理")),
    .init(id: "card.screenshotNow", title: "截取当前画面", detail: "按设定格式和位置保存正在播放的画面。",
      context: "下载与截图 › 截图", destination: .card(.download, "截图")),
    .init(id: "card.historyToken", title: "服务器访问令牌", detail: "bili-history 的可选 api_token，只保存在本机加密存储。",
      context: "隐私 › 观看数据", destination: .card(.privacy, "观看数据")),
    .init(id: "card.backup", title: "备份与恢复", detail: "导出或导入非敏感偏好。",
      context: "高级 › 备份与恢复", destination: .card(.advanced, "备份与恢复")),
    .init(id: "page.thanks", title: "致谢", detail: "满屏使用的开源项目与许可说明。",
      context: "应用", destination: .page(.acknowledgements)),
    .init(id: "ai.presets", title: "预设", detail: "内置与自定义 AI 预设、排序与启用状态。",
      context: "AI › 预设", destination: .card(.ai, "预设")),
    .init(id: "ai.materials", title: "默认发送的内容", detail: "字幕、总结、弹幕、评论与个人历史。",
      context: "AI", destination: .card(.ai, "默认发送的内容")),
    .init(id: "ai.conversations", title: "对话与保存", detail: "本机保存回答与对话、保存期限和清除全部。",
      context: "AI", destination: .card(.ai, "对话与保存")),
    .init(id: "ai.style", title: "回答风格", detail: "详细程度、系统提示词和流式响应。",
      context: "AI", destination: .card(.ai, "回答风格")),
    .init(id: "ai.services", title: "AI 服务", detail: "ChatGPT 套餐与各家 API 服务的密钥、模型和终结点。",
      context: "AI", destination: .card(.ai, "AI 服务")),
  ]
}

private struct SettingsSearchView: View {
  let results: [SettingsSearchResult]
  let select: (SettingsSearchResult) -> Void
  @Environment(\.colorScheme) private var scheme

  private var grouped: [(title: String, results: [SettingsSearchResult])] {
    var groups: [(title: String, results: [SettingsSearchResult])] = []
    for result in results {
      if let index = groups.firstIndex(where: { $0.title == result.context }) {
        groups[index].results.append(result)
      } else {
        groups.append((result.context, [result]))
      }
    }
    return groups
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if results.isEmpty {
          VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(Theme.tertiaryText(scheme))
            Text("没有找到相关设置").font(Theme.Font.headline)
            Text("试试「代理」「倍速」「通知」或「AI」。").font(Theme.Font.caption)
              .foregroundStyle(Theme.secondaryText(scheme))
          }
          .frame(maxWidth: .infinity, minHeight: 220)
        } else {
          ForEach(grouped, id: \.title) { group in
            VStack(alignment: .leading, spacing: 8) {
              Text(group.title).font(Theme.Font.section).padding(.leading, 10)
              VStack(spacing: 0) {
                ForEach(group.results) { result in
                  Button { select(result) } label: {
                    HStack(spacing: 12) {
                      SettingLabel(title: result.title, detail: result.detail)
                      Spacer(minLength: 0)
                      Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryText(scheme))
                    }
                    .padding(.horizontal, 14).frame(minHeight: 52).contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  if result.id != group.results.last?.id { Hairline().padding(.leading, 14) }
                }
              }.cardSurface(scheme)
            }
          }
        }
      }
      .padding(.horizontal, 28).padding(.vertical, 16).frame(maxWidth: 760, alignment: .leading)
    }
  }
}

/// One titled card in the right pane. Every group uses this instead of a native `Form`, so the
/// section heading, row heights and separators match the AI cards already in the window.
private struct SettingsSectionCard<Content: View>: View {
  let title: String
  var footer: String?
  let content: Content
  @Environment(\.colorScheme) private var scheme

  init(title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.footer = footer
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(Theme.Font.section).padding(.leading, 10)
      VStack(spacing: 0) { content }.cardSurface(scheme)
      if let footer {
        Text(footer).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true).padding(.leading, 10)
      }
    }
  }
}

/// 设置 › 高级 › 备份与恢复: portable preferences; credentials are deliberately out of scope.
private struct SettingsBackupPage: View {
  @ObservedObject var settings: M7SettingsModel
  var body: some View {
    ScrollView {
      SettingsSectionCard(title: "备份与恢复") { SettingsBackupContent(settings: settings) }
        .padding(.horizontal, 28).padding(.vertical, 16).frame(maxWidth: 760, alignment: .leading)
    }
  }
}

private struct SettingsBackupContent: View {
  @ObservedObject var settings: M7SettingsModel
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(spacing: 0) {
      SettingsCardRow(title: "导出非敏感设置", detail: "保存为 JSON 文件，可用于迁移到另一台 Mac。") {
        Button("导出设置…") { settings.exportSettings() }
      }
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "从备份恢复", detail: "替换备份中非敏感设置的当前值，其他设置保持不变。") {
        Button("导入设置…") { settings.importSettings() }
      }
      Hairline().padding(.leading, 14)
      Text("不包含登录、AI、代理密码及自建历史服务器地址。导入前会验证整个文件，验证失败时不会更改任何设置。")
        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 12)
      if let status = settings.status {
        Hairline().padding(.leading, 14)
        Text(status).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 10)
      }
    }
  }
}

private struct SettingsCategoryView: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  let group: MacSettingGroup
  let focusSection: String?
  let focusRevision: Int
  @State private var confirmClear = false
  @Environment(\.colorScheme) private var scheme

  private func anchor(_ title: String) -> String { "\(group.rawValue).\(title)" }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 18) {
          ForEach(MacSettingsCatalog.sections(of: group), id: \.title) { section in
            SettingsSectionCard(title: section.title, footer: footer(section.title)) {
              cardRows(section)
            }.id(anchor(section.title))
          }
          extraCards
          if let status = settings.status {
            Text(status).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
              .padding(.leading, 10)
          }
        }
        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 28)
        .frame(maxWidth: 760, alignment: .leading)
      }
      .task(id: focusRevision) {
        guard let section = focusSection else { return }
        withAnimation(Theme.hoverAnimation) { proxy.scrollTo(anchor(section), anchor: .top) }
      }
    }
    .confirmationDialog("清除图片缓存？", isPresented: $confirmClear) {
      Button("清除", role: .destructive) { Task { await settings.clearImageCache() } }
      Button("取消", role: .cancel) {}
    } message: { Text("封面和头像会在浏览时重新加载。登录信息、下载文件和观看记录不受影响。") }
  }

  @ViewBuilder private func cardRows(_ section: (title: String, descriptors: [MacSettingDescriptor])) -> some View {
    if section.descriptors.contains(where: { MacSettingsCatalog.openModeKeys.contains($0.key) }) {
      openModeRow
      Hairline().padding(.leading, 14)
    }
    let rows = section.descriptors.filter {
      !MacSettingsCatalog.openModeKeys.contains($0.key)
        && !MacSettingsCatalog.playerBarKeys.contains($0.key)
    }
    ForEach(rows, id: \.key) { descriptor in
      row(for: descriptor)
      if descriptor.key != rows.last?.key { Hairline().padding(.leading, 14) }
    }
    trailingRows(section.title)
  }

  @ViewBuilder private func row(for descriptor: MacSettingDescriptor) -> some View {
    if descriptor.key == .livePaidConfirmThreshold {
      paidConfirmRow(descriptor)
    } else {
      SettingRow(settings: settings, descriptor: descriptor, card: true)
        .disabled(group == .live && descriptor.section == "画面特效"
          && settings.values.bool(.livePureMode))
    }
  }

  private var openModeRow: some View {
    SettingsCardRow(title: "打开视频时", detail: "视频在哪里开始播放。") {
      Picker("", selection: Binding(get: { MacOpenMode(settings.values) }, set: { mode in
        for (key, value) in mode.values { settings.set(key, value) }
      })) {
        ForEach(MacOpenMode.allCases, id: \.self) { Text($0.title).tag($0) }
      }.labelsHidden()
    }
  }

  private func paidConfirmRow(_ descriptor: MacSettingDescriptor) -> some View {
    SettingsCardRow(title: descriptor.title, detail: descriptor.detail, controlWidth: 130) {
      HStack {
        TextField(
          "额外确认阈值",
          value: Binding(
            get: { settings.values.number(.livePaidConfirmThreshold) / 100 },
            set: { value in
              guard value.isFinite else { return }
              settings.set(.livePaidConfirmThreshold, .number(min(1_000_000_000, max(0, (value * 100).rounded()))))
            }), format: .number.precision(.fractionLength(0...2)), prompt: Text("100")
        ).labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
        Text("电池")
      }
    }
    .disabled(!settings.values.bool(.liveAllowPaidGifts))
  }

  @ViewBuilder private func trailingRows(_ section: String) -> some View {
    switch (group, section) {
    case (.danmaku, "外观"):
      Hairline().padding(.leading, 14)
      DanmakuAreaRow(model: model)
    case (.danmaku, "显示与屏蔽"):
      Hairline().padding(.leading, 14)
      DanmakuShieldEditor(style: .settings).padding(.vertical, 4)
    case (.playback, "省电"):
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "当前状态", detail: "自动模式根据电池和机身温度调整。") {
        PowerStatusLine()
      }
    case (.privacy, "观看数据"):
      Hairline().padding(.leading, 14)
      WatchHistoryTokenRow(store: model.watchHistory)
    case (.download, "截图"):
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "截取当前画面", detail: "按上面的格式和位置保存正在播放的画面。") {
        Button("截取画面") { settings.takeScreenshot() }
          .disabled(!model.canTakeScreenshot || model.screenshotBusy)
      }
    default:
      EmptyView()
    }
  }

  @ViewBuilder private var extraCards: some View {
    switch group {
    case .interface:
      SettingsSectionCard(title: "图片缓存") {
        SettingsCardRow(title: "封面与头像缓存", detail: "清除后浏览时会重新下载图片。") {
          Button(settings.clearing ? "正在清除…" : "清除图片缓存") { confirmClear = true }
            .disabled(!settings.canClearImages)
        }
      }.id(anchor("图片缓存"))
    case .network:
      SettingsSectionCard(title: "代理") {
        ProxySettingsCard(model: model.proxySettingsModel).padding(.horizontal, 14).padding(.vertical, 10)
      }.id(anchor("代理"))
    case .advanced:
      SettingsSectionCard(title: "备份与恢复") {
        SettingsBackupContent(settings: settings)
      }.id(anchor("备份与恢复"))
    default:
      EmptyView()
    }
  }

  private func footer(_ section: String) -> String? {
    guard group == .interface, section == "导航" else { return nil }
    return "隐藏的项目仍可从菜单栏的「前往」打开。"
  }
}

/// 设置 › 隐私 › bili-history: the credential never enters the preferences store.
private struct WatchHistoryTokenRow: View {
  @ObservedObject var store: WatchHistoryStore
  @Environment(\.colorScheme) private var scheme
  @State private var testing = false
  @State private var confirmClear = false
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      SettingsCardRow(title: "服务器访问令牌", detail: "服务器设置了 api_token 时填写；只保存在本机加密存储。") {
        HStack(spacing: 8) {
          SecureField("可选", text: Binding(get: { store.tokenDraft }, set: { store.setTokenDraft($0) }))
            .textFieldStyle(.roundedBorder).labelsHidden()
          // 地址非法时也要能点：由 testConnection 给出具体原因，而不是静默禁用按钮。
          Button {
            guard !testing else { return }
            testing = true
            Task { await store.testConnection(); testing = false }
          } label: {
            if testing { ProgressView().controlSize(.small) } else { Text("测试连接") }
          }.fixedSize().disabled(testing)
        }
      }
      if let status = store.serverStatus {
        Text(status).font(Theme.Font.caption).foregroundStyle(.secondary)
      }
      if let status = store.testStatus {
        Text(status).font(Theme.Font.caption).foregroundStyle(.secondary)
      }
      SettingsCardRow(title: "本机观看状态缓存", detail: "清除后，再看列表时会重新从服务器读取观看状态和进度。") {
        Button("清除本机缓存") { confirmClear = true }
      }
    }
    .confirmationDialog("清除本机观看状态缓存？", isPresented: $confirmClear) {
      Button("清除", role: .destructive) { store.clearCache() }
      Button("取消", role: .cancel) {}
    } message: {
      Text("缓存清除后不可恢复，下次浏览时会重新从服务器读取。")
    }
  }
}

/// 设置 › 播放 › 省电's footer: what power saving is doing now, following `PowerState`.
private struct PowerStatusLine: View {
  @ObservedObject private var power = PowerState.shared
  var body: some View { Text(power.settingsStatus) }
}

/// Title plus an optional one-line explanation, the label of every settings row.
struct SettingLabel: View {
  let title: String
  var detail = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      if !detail.isEmpty {
        Text(detail).font(Theme.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// How a number setting reads: 倍速 as 「1.0×」, durations in 秒, volume and opacity in %,
/// cache sizes in MB, matching the titles and notes in the catalog.
private struct NumberUnit {
  var symbol = ""
  var scale = 1.0
  var fractionDigits: ClosedRange<Int> = 0...2
  init(_ key: MacSettingKey) {
    switch key {
    case .speed, .temporarySpeed, .danmakuSpeed: symbol = "×"; fractionDigits = 1...2
    case .stepForward, .stepBackward, .cacheSeconds: symbol = "秒"; fractionDigits = 0...0
    case .playerControlBarIdleDelay: symbol = "秒"; fractionDigits = 0...2
    case .liveDanmakuAggregationWindow: symbol = "秒"; fractionDigits = 0...1
    case .volume, .maxVolume: symbol = "%"; fractionDigits = 0...0
    case .danmakuOpacity: symbol = "%"; scale = 100; fractionDigits = 0...0
    case .cacheMB, .backCacheMB: symbol = "MB"; fractionDigits = 0...0
    default: break
    }
  }
}

/// A card row: label left, control right, identical to the AI settings cards. Used by catalog rows
/// and by the extra cards that do not own a `MacSettingKey`.
struct SettingsCardRow<Control: View>: View {
  let title: String
  var detail = ""
  var controlWidth: CGFloat = 260
  let control: Control
  @Environment(\.colorScheme) private var scheme

  init(title: String, detail: String = "", controlWidth: CGFloat = 260,
    @ViewBuilder control: () -> Control) {
    self.title = title
    self.detail = detail
    self.controlWidth = controlWidth
    self.control = control()
  }

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      SettingLabel(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
      // The width is a ceiling, not a reservation: a short value such as 「默认位置」 must not
      // steal space from the explanation on its left.
      control.frame(maxWidth: controlWidth, alignment: .trailing)
    }
    .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 52)
  }
}

struct SettingRow: View {
  @ObservedObject var settings: M7SettingsModel
  let descriptor: MacSettingDescriptor
  /// `true` renders the IINA-style card row; `false` keeps the native `Form` row used by the
  /// player-bar editor.
  var card = false
  private var key: MacSettingKey { descriptor.key }
  private var reason: String? { settings.reason(descriptor) }
  private var label: SettingLabel {
    SettingLabel(title: descriptor.title, detail: reason.map { "不可用：\($0)" } ?? descriptor.detail)
  }
  private var cardDetail: String { reason.map { "不可用：\($0)" } ?? descriptor.detail }

  var body: some View {
    Group {
      if card {
        SettingsCardRow(title: descriptor.title, detail: cardDetail,
          controlWidth: controlWidth) { control }
      } else {
        formBody
      }
    }.disabled(reason != nil)
  }

  @ViewBuilder private var formBody: some View {
    switch descriptor.control {
    case .toggle:
      Toggle(isOn: Binding(get: { settings.values.bool(key) }, set: { settings.set(key, .bool($0)) })) { label }
        .toggleStyle(.switch).controlSize(.small)
    case .choice(let choices):
      Picker(selection: Binding(get: { choices.firstIndex { $0.value == settings.values[key] } ?? 0 },
        set: { settings.set(key, choices[$0].value) })) {
        ForEach(choices.indices, id: \.self) { Text(choices[$0].title).tag($0) }
      } label: { label }
    case .number, .text, .color, .directory, .executable:
      LabeledContent { control } label: { label }
    }
  }

  /// The control alone, so the same binding drives both form rows and card rows.
  @ViewBuilder private var control: some View {
    switch descriptor.control {
    case .toggle:
      Toggle("", isOn: Binding(get: { settings.values.bool(key) }, set: { settings.set(key, .bool($0)) }))
        .toggleStyle(.switch).controlSize(.small).labelsHidden()
    case .choice(let choices):
      Picker("", selection: Binding(get: { choices.firstIndex { $0.value == settings.values[key] } ?? 0 },
        set: { settings.set(key, choices[$0].value) })) {
        ForEach(choices.indices, id: \.self) { Text(choices[$0].title).tag($0) }
      }.labelsHidden()
    case .number(let range, let step):
      let unit = NumberUnit(key)
      // Shown in the unit's scale (opacity as a percentage); stored as the catalog defines it.
      let value = Binding(get: { settings.values.number(key) * unit.scale },
        set: { settings.set(key, .number($0 / unit.scale)) })
      HStack(spacing: 6) {
        HStack(spacing: 2) {
          TextField("", value: value, format: .number.precision(.fractionLength(unit.fractionDigits)))
            .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 64).labelsHidden()
          if !unit.symbol.isEmpty {
            Text(unit.symbol).monospacedDigit().foregroundStyle(.secondary).fixedSize()
          }
        }
        Stepper("", value: value, in: range.lowerBound * unit.scale...range.upperBound * unit.scale,
          step: step * unit.scale).labelsHidden()
      }
    case .text:
      TextField(textPlaceholder, text: Binding(
        get: { settings.values.text(key) },
        set: { settings.set(key, .text($0)) }))
        .textFieldStyle(.roundedBorder).frame(width: 260, alignment: .trailing)
        .multilineTextAlignment(.trailing).labelsHidden()
        .help(key == .downloadNamingTemplate
          ? "可用占位符：{up} UP 主、{title} 标题、{bvid} BV 号、{cid} 分 P 编号、{page} 分 P 序号、{date} 投稿日期。未知占位符原样保留；多 P 未写 {page} 时自动补序号。"
          : "")
    case .color:
      HStack(spacing: 8) {
        ColorPicker("", selection: Binding(
          get: { Color(themeHex: settings.values.text(key)) },
          set: { settings.set(key, .text($0.themeHex)) }))
          .labelsHidden().frame(width: 44, height: 22)
        Text(settings.values.text(key)).font(Theme.Font.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
    case .directory, .executable:
      HStack(spacing: 8) {
        Text(pathText).font(Theme.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: 180, alignment: .trailing).help(settings.values.text(key))
        Button("选择…") { settings.choosePath(descriptor) }
        if case .directory = descriptor.control {
          Button { settings.openFolder(key) } label: { Image(systemName: "folder") }
            .disabled(settings.values.text(key).isEmpty).help("在 Finder 中显示")
        }
        if key == .customMpv || key == .customLibMpv {
          Button("使用内置") { settings.set(key, .text("")) }.disabled(settings.values.text(key).isEmpty)
        }
      }
    }
  }

  private var controlWidth: CGFloat {
    switch descriptor.control {
    case .toggle: 52
    case .number: 130
    case .directory, .executable: 360
    case .text, .color, .choice: 260
    }
  }

  private var textPlaceholder: String {
    switch key {
    case .historyServer: "http://192.168.1.10:8899"
    case .downloadNamingTemplate: DownloadNaming.defaultTemplate
    default: ""
    }
  }

  private var pathText: String {
    let path = settings.values.text(key)
    if path.isEmpty { return key == .customMpv || key == .customLibMpv ? "内置" : "默认位置" }
    return (path as NSString).abbreviatingWithTildeInPath
  }
}

/// The players a danmaku change applies to right away (the main one plus an open episode or room).
@MainActor private func danmakuPlayers(_ model: AppModel) -> [PlayerModel] {
  var seen = Set<ObjectIdentifier>()
  return [model.player, model.pgcPlayback?.player, model.livePlayback?.player].compactMap { $0 }
    .filter { seen.insert(ObjectIdentifier($0)).inserted }
}

/// 弹幕 › 外观 › 显示区域, the same stored preference the player's danmaku panel changes.
private struct DanmakuAreaRow: View {
  @ObservedObject var model: AppModel
  @State private var area: Double = 1
  var body: some View {
    SettingsCardRow(title: "显示区域", detail: "滚动和顶部弹幕可以占用的画面高度。") {
      Picker("", selection: Binding(get: { area }, set: { value in
        area = value
        for player in danmakuPlayers(model) { player.setDanmakuArea(value) }
      })) {
        Text("四分之一").tag(0.25)
        Text("半屏").tag(0.5)
        Text("全屏").tag(1.0)
      }.labelsHidden()
    }
    .onAppear { area = model.player.danmakuArea }
  }
}

/// 弹幕 › 屏蔽: the shared `DanmakuShieldEditor`, so the settings window and the player's
/// danmaku panel show the same list, the same source choice and the same wording.
private struct DanmakuShieldSection: View {
  var body: some View {
    Section {
      DanmakuShieldEditor(style: .settings)
    } header: {
      Text("屏蔽")
    }
  }
}


// MARK: - 致谢

/// 设置 › 致谢: every open-source project Manping took code, resources or libraries from, from
/// `Acknowledgements.all` (the same list the README and the About panel use). Bili.Copilot, the
/// Windows original, leads in a card of its own.
private struct AcknowledgementsPage: View {
  @Environment(\.colorScheme) private var scheme
  private var original: Acknowledgement? { Acknowledgements.all.first }
  private var noticesFolder: URL? {
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("ThirdPartyNotices"),
      FileManager.default.fileExists(atPath: url.path) else { return nil }
    return url
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        Text("满屏站在这些开源项目之上。感谢每一位作者与维护者。")
          .font(Theme.Font.body).foregroundStyle(Theme.secondaryText(scheme))
        if let original { featuredCard(original) }
        ForEach(Acknowledgement.Group.allCases, id: \.self) { group in
          let entries = Acknowledgements.entries(in: group).filter { $0.name != original?.name }
          if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              Text(group.title).font(Theme.Font.headline).foregroundStyle(Theme.text(scheme))
              VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                  if index > 0 { Divider().padding(.leading, 14) }
                  AcknowledgementRow(entry: entry)
                }
              }.cardSurface(scheme)
            }
          }
        }
        HStack(spacing: 12) {
          Text("许可全文随应用附在 Contents/Resources/ThirdPartyNotices。")
            .font(Theme.Font.caption).foregroundStyle(Theme.tertiaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          if let folder = noticesFolder {
            Button("在访达中显示") { NSWorkspace.shared.open(folder) }
              .buttonStyle(AppButtonStyle(size: .small))
          }
        }
      }
      .frame(maxWidth: 640, alignment: .leading).padding(20).frame(maxWidth: .infinity)
    }
  }

  private func featuredCard(_ entry: Acknowledgement) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("满屏由 \(entry.name) 移植而来").font(Theme.Font.section).foregroundStyle(Theme.text(scheme))
      HStack(spacing: 8) {
        Text(entry.author).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        LicenseCapsule(text: entry.license)
      }
      Text(entry.contribution).font(Theme.Font.body).foregroundStyle(Theme.secondaryText(scheme))
        .fixedSize(horizontal: false, vertical: true)
      Button("打开项目主页") { open(entry.url) }.buttonStyle(AppButtonStyle(role: .primary))
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
    .cardSurface(scheme, radius: Theme.Radius.lg)
  }
}

@MainActor private func open(_ link: String) {
  if let url = URL(string: link) { ExternalWebLink.open(url) }
}

private struct LicenseCapsule: View {
  let text: String
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    Text(text).font(Theme.Font.caption2.weight(.medium)).foregroundStyle(Theme.accentText(scheme))
      .lineLimit(1).truncationMode(.tail)
      .padding(.horizontal, 8).frame(height: 20)
      .background(Theme.selectedFill(scheme), in: Capsule())
  }
}

private struct AcknowledgementRow: View {
  let entry: Acknowledgement
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false
  var body: some View {
    Button { open(entry.url) } label: {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(entry.name).font(Theme.Font.headline).foregroundStyle(Theme.text(scheme))
              .fixedSize(horizontal: false, vertical: true)
            if !entry.author.isEmpty {
              Text(entry.author).font(Theme.Font.caption).foregroundStyle(Theme.tertiaryText(scheme)).lineLimit(1)
            }
            if !entry.license.isEmpty { LicenseCapsule(text: entry.license) }
          }
          Text(entry.contribution).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium))
          .foregroundStyle(Theme.tertiaryText(scheme)).padding(.top, 3)
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(hovering ? Theme.fillHover(scheme) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { value in withAnimation(Theme.hoverAnimation) { hovering = value } }
    .help(entry.url)
  }
}
