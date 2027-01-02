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

/// 设置页里的专属页面（不是普通卡片）。连续布局里它们作为所属分组下的一张内嵌区块出现，
/// 具体落点见 `SettingsAnchor.pageAnchor`。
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

/// 左侧导航项：一个设置分组，或最下方的致谢。
enum SettingsSidebarItem: Hashable {
  case group(MacSettingGroup)
  case acknowledgements

  var title: String {
    switch self {
    case .group(let group): group.rawValue
    case .acknowledgements: SettingsPage.acknowledgements.title
    }
  }
}

/// 连续设置页里的滚动锚点。侧栏和分组页头指向分组锚点，搜索命中指向具体卡片。
enum SettingsAnchor {
  static let acknowledgements = "settings.anchor.致谢"
  static func group(_ group: MacSettingGroup) -> String { "settings.anchor.group.\(group.rawValue)" }
  static func card(_ group: MacSettingGroup, _ title: String) -> String { "settings.anchor.card.\(group.rawValue).\(title)" }

  static func pageAnchor(_ page: SettingsPage) -> String {
    switch page {
    case .playerBar: card(.controls, "播放控制条")
    case .recommendationFilters: card(.general, "推荐过滤")
    case .sync: card(.general, "iCloud 同步")
    case .settingsBackup: card(.advanced, "备份与恢复")
    case .acknowledgements: acknowledgements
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
  /// 左侧高亮项：点击导航时立即更新，平时跟随右侧连续页面的滚动位置。
  @Published var active: SettingsSidebarItem = .group(.general)
  @Published var query = ""
  /// Bumped on every explicit navigation so clicking the same item again still scrolls back to it.
  @Published var navigationRevision = 0
  /// 本次导航要滚动到的锚点；滚动完成后清空。
  @Published private(set) var scrollTarget: String?
  /// 点击导航后的程序化滚动期间暂停滚动监听，避免高亮途经的分组。
  private(set) var isNavigating = false

  func select(group: MacSettingGroup, section: String? = nil) {
    query = ""
    active = .group(group)
    scrollTarget = section.map { SettingsAnchor.card(group, $0) } ?? SettingsAnchor.group(group)
    isNavigating = true
    navigationRevision += 1
  }

  func select(_ page: SettingsPage) {
    query = ""
    switch page {
    case .acknowledgements: active = .acknowledgements
    case .playerBar: active = .group(.controls)
    case .recommendationFilters, .sync: active = .group(.general)
    case .settingsBackup: active = .group(.advanced)
    }
    scrollTarget = SettingsAnchor.pageAnchor(page)
    isNavigating = true
    navigationRevision += 1
  }

  func navigate(_ destination: SettingsDestination) {
    switch destination {
    case .card(let group, let title): select(group: group, section: title)
    case .page(let page): select(page)
    }
  }

  /// 滚动监听回报当前位于页面顶部的分组。
  func reveal(_ item: SettingsSidebarItem) {
    guard !isNavigating else { return }
    if active != item { active = item }
  }

  /// 程序化滚动结束：恢复滚动监听并清掉一次性的滚动目标。
  func finishNavigation(_ revision: Int) {
    guard navigationRevision == revision else { return }
    isNavigating = false
    scrollTarget = nil
  }

  /// 用户开始亲自滚动时立即交还监听权。
  func interruptNavigation() {
    isNavigating = false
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
    window.setFrameAutosaveName("SettingsWindow")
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

/// 连续滚动式设置窗口：左侧是固定的分组导航（搜索 + 十二个分组 + 致谢），右侧把所有设置按分组
/// 纵向排进同一张可滚动的页面；点击左侧分组滚动到对应位置，页面滚动时左侧高亮跟随当前分组，
/// 搜索命中项仍可精确定位到具体卡片。
private struct SettingsLayout: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var selection: SettingsSelection

  private var isSearching: Bool {
    !selection.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    HStack(spacing: 0) {
      SettingsSidebar(selection: selection)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .floatingGlassSurface()
        .padding([.leading, .top, .bottom], Theme.panelInset)

      Group {
        if isSearching {
          SettingsSearchView(results: SettingsSearch.results(for: selection.query)) { result in
            selection.navigate(result.destination)
          }
        } else {
          SettingsContinuousPage(model: model, settings: settings, selection: selection)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .overlay(alignment: .top) { FeedbackToastHost() }
    }
    .background(GlassBackdrop())
    .ignoresSafeArea(.container, edges: .top)
  }
}

/// 左侧导航：搜索框下方是分组列表（十二个分组 + 致谢）。点击滚动到右侧对应分组，
/// 高亮项跟随右侧页面当前滚动位置。
private struct SettingsSidebar: View {
  @ObservedObject var selection: SettingsSelection
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(spacing: 6) {
      // Traffic lights sit in this empty strip when the title bar is transparent.
      Color.clear.frame(height: 36)
      searchField
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(MacSettingGroup.allCases, id: \.self) { group in
            navRow(title: group.rawValue, symbol: group.symbol, selected: selection.active == .group(group)) {
              selection.select(group: group)
            }
            .demoAnchor("settings.\(group.rawValue)")
          }
          Spacer(minLength: 8)
          Divider().padding(.horizontal, 6)
          navRow(title: SettingsPage.acknowledgements.title, symbol: "heart",
            selected: selection.active == .acknowledgements) {
            selection.select(.acknowledgements)
          }
          .demoAnchor("settings.致谢")
          .padding(.bottom, 8)
        }
        .animation(Theme.hoverAnimation, value: selection.active)
      }
      .scrollIndicators(.hidden)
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

  private func navRow(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 12)).frame(width: 18)
        Text(title).font(Theme.Font.body)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
    }
    .buttonStyle(SidebarRowStyle(selected: selected))
    .help(title)
  }
}

/// 右侧的连续设置页：所有分组按侧栏顺序纵向排列在同一张滚动页面里。每个分组和卡片都挂上
/// 锚点供侧栏/搜索定位；分组位置实时回报给 `SettingsSelection` 驱动左侧高亮。
private struct SettingsContinuousPage: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var selection: SettingsSelection

  private nonisolated static let space = "settings.continuous.scroll"
  /// 分组顶部留白，也是滚动定位到分组后标题距离窗口顶部的距离。
  private static let groupTopInset: CGFloat = 36
  /// 分组包装层顶部越过这条线即视为当前分组。
  private static let activationLine: CGFloat = 80
  private static let items: [SettingsSidebarItem] =
    MacSettingGroup.allCases.map(SettingsSidebarItem.group) + [.acknowledgements]

  @State private var anchors: [SettingsSidebarItem: CGFloat] = [:]
  @State private var contentEndY: CGFloat = .infinity
  /// 一次性状态文字（导出、清缓存、路径错误等）挂在触发时用户所在的分组末尾。
  @State private var statusGroup: MacSettingGroup?

  var body: some View {
    GeometryReader { viewport in
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(MacSettingGroup.allCases, id: \.self) { group in
              SettingsGroupSection(model: model, settings: settings, group: group,
                status: statusGroup == group ? settings.status : nil)
                .padding(.top, Self.groupTopInset)
                .id(SettingsAnchor.group(group))
                .onGeometryChange(for: CGFloat.self) { geometry in
                  geometry.frame(in: .named(Self.space)).minY
                } action: { y in
                  anchors[.group(group)] = y
                  syncActive(viewportHeight: viewport.size.height)
                }
            }
            AcknowledgementsSection()
              .padding(.top, Self.groupTopInset)
              .padding(.bottom, 48)
              .id(SettingsAnchor.acknowledgements)
              .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.frame(in: .named(Self.space)).minY
              } action: { y in
                anchors[.acknowledgements] = y
                syncActive(viewportHeight: viewport.size.height)
              }
            Color.clear.frame(height: 1)
              .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.frame(in: .named(Self.space)).minY
              } action: { y in contentEndY = y }
          }
          .padding(.horizontal, 28)
          .frame(maxWidth: 760, alignment: .leading)
        }
        .coordinateSpace(.named(Self.space))
        .onChange(of: settings.status) { _, status in
          guard status != nil else { return }
          if case .group(let group) = selection.active { statusGroup = group } else { statusGroup = nil }
        }
        .onScrollPhaseChange { _, phase in
          switch phase {
          case .idle:
            if !selection.isNavigating { syncActive(viewportHeight: viewport.size.height) }
          case .tracking, .interacting, .decelerating:
            selection.interruptNavigation()
          default:
            break
          }
        }
        .task(id: selection.navigationRevision) {
          guard let anchor = selection.scrollTarget else { return }
          let revision = selection.navigationRevision
          // 首次打开窗口时等滚动视图完成一轮布局，再定位到目标。
          try? await Task.sleep(for: .milliseconds(40))
          guard !Task.isCancelled else { return }
          withAnimation(Theme.hoverAnimation) { proxy.scrollTo(anchor, anchor: .top) }
          try? await Task.sleep(for: .milliseconds(440))
          guard !Task.isCancelled else { return }
          selection.finishNavigation(revision)
          syncActive(viewportHeight: viewport.size.height)
        }
      }
    }
  }

  /// 按各分组包装层在滚动视口里的位置计算当前分组；滚到底时最后一项（致谢）胜出。
  private func syncActive(viewportHeight: CGFloat) {
    guard !selection.isNavigating, viewportHeight > 0 else { return }
    if contentEndY <= viewportHeight + 1, let last = Self.items.last {
      selection.reveal(last)
      return
    }
    var current = Self.items[0]
    for item in Self.items {
      guard let y = anchors[item] else { continue }
      if y <= Self.activationLine { current = item } else { break }
    }
    selection.reveal(current)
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
    .init(id: "virtual.playlistEnd", title: "列表播完后", detail: "当前列表结束后停止播放，或继续播放相关推荐。",
      context: "播放 › 连续播放", destination: .card(.playback, "连续播放")),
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
        Text("搜索结果").font(Theme.Font.title).foregroundStyle(Theme.text(scheme))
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
      .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 28).frame(maxWidth: 760, alignment: .leading)
    }
  }
}

/// One titled card in the right pane. Every group uses this instead of a native `Form`, so the
/// section heading, row heights and separators match the AI cards already in the window.
struct SettingsSectionCard<Content: View>: View {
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
      Text(title).font(Theme.Font.section).foregroundStyle(Theme.text(scheme)).padding(.leading, 10)
      VStack(spacing: 0) { content }.cardSurface(scheme)
      if let footer {
        Text(footer).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true).padding(.leading, 10)
      }
    }
  }
}

/// 设置 › 高级 › 备份与恢复: portable preferences; credentials are deliberately out of scope.
private struct SettingsBackupContent: View {
  @ObservedObject var settings: M7SettingsModel
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(spacing: 0) {
      SettingsCardRow(title: "导出非敏感设置", detail: "保存为 JSON 文件，可用于迁移到另一台 Mac。") {
        Button("导出设置…") { settings.exportSettings() }
          .buttonStyle(AppButtonStyle(size: .small))
      }
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "从备份恢复", detail: "替换备份中非敏感设置的当前值，其他设置保持不变。") {
        Button("导入设置…") { settings.importSettings() }
          .buttonStyle(AppButtonStyle(size: .small))
      }
      Hairline().padding(.leading, 14)
      Text("不包含登录、AI、代理密码及自建历史服务器地址。导入前会验证整个文件，验证失败时不会更改任何设置。")
        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 12)
      if let status = settings.status {
        Hairline().padding(.leading, 14)
        SettingsStatusLine(message: status, tone: SettingsStatusLine.tone(for: status))
          .padding(.horizontal, 14).padding(.vertical, 10)
      }
    }
  }
}

/// 连续页面里的一个设置分组：大标题下按信息架构顺序列出本分组的卡片或专属视图。
/// 每张卡片各自带锚点，供搜索命中和侧栏定位。
private struct SettingsGroupSection: View {
  @ObservedObject var model: AppModel
  @ObservedObject var settings: M7SettingsModel
  let group: MacSettingGroup
  /// 本分组末尾显示的状态文字；只有触发操作时所在的分组会收到它。
  var status: String? = nil
  @State private var confirmClear = false
  @Environment(\.colorScheme) private var scheme

  /// 分组标题与第一张卡片、以及卡片之间的间距，同时也是定位到卡片后的顶部留白。
  private static let blockInset: CGFloat = 24

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(group.rawValue)
        .font(Theme.Font.title).foregroundStyle(Theme.text(scheme))
      blocks
      if let status {
        Text(status).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .padding(.leading, 10).padding(.top, 14)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .confirmationDialog("清除图片缓存？", isPresented: $confirmClear) {
      Button("清除", role: .destructive) { Task { await settings.clearImageCache() } }
      Button("取消", role: .cancel) {}
    } message: { Text("封面和头像会在浏览时重新加载。登录信息、下载文件和观看记录不受影响。") }
  }

  @ViewBuilder private var blocks: some View {
    if group == .ai {
      M8AISettingsView(model: model.aiSettings)
    } else {
      ForEach(MacSettingsNavigation.sectionTitles(for: group), id: \.self) { title in
        sectionBlock(title)
          .padding(.top, Self.blockInset)
          .id(SettingsAnchor.card(group, title))
      }
    }
  }

  @ViewBuilder private func sectionBlock(_ title: String) -> some View {
    switch (group, title) {
    case (.general, "推荐过滤"):
      RecommendationFilterSettingsView(model: model)
    case (.general, "iCloud 同步"):
      SyncSettingsPage()
    case (.controls, "播放控制条"):
      PlayerBarCustomizer(settings: settings, embedded: true)
    case (.interface, "图片缓存"):
      SettingsSectionCard(title: "图片缓存") {
        SettingsCardRow(title: "封面与头像缓存", detail: "清除后浏览时会重新下载图片。") {
          Button(settings.clearing ? "正在清除…" : "清除图片缓存") { confirmClear = true }
            .buttonStyle(AppButtonStyle(size: .small))
            .disabled(!settings.canClearImages)
        }
      }
    case (.network, "代理"):
      SettingsSectionCard(title: "代理") {
        ProxySettingsCard(model: model.proxySettingsModel).padding(.horizontal, 14).padding(.vertical, 10)
      }
    case (.advanced, "备份与恢复"):
      SettingsSectionCard(title: "备份与恢复") {
        SettingsBackupContent(settings: settings)
      }
    default:
      if let section = MacSettingsCatalog.sections(of: group).first(where: { $0.title == title }) {
        SettingsSectionCard(title: section.title, footer: footer(section.title)) {
          cardRows(section)
        }
      }
    }
  }

  @ViewBuilder private func cardRows(_ section: (title: String, descriptors: [MacSettingDescriptor])) -> some View {
    if group == .general, section.title == "行为" {
      openModeRow
      Hairline().padding(.leading, 14)
    }
    let rows = section.descriptors.filter {
      !MacSettingsCatalog.openModeKeys.contains($0.key)
        && !MacSettingsCatalog.playerBarKeys.contains($0.key)
        && !MacSettingsCatalog.playlistEndKeys.contains($0.key)
    }
    ForEach(rows, id: \.key) { descriptor in
      row(for: descriptor)
      if descriptor.key != rows.last?.key { Hairline().padding(.leading, 14) }
    }
    trailingRows(section.title)
  }

  @ViewBuilder private func row(for descriptor: MacSettingDescriptor) -> some View {
    if descriptor.key == .historyServer {
      HistoryServerSettingRow(settings: settings, store: model.watchHistory, descriptor: descriptor)
    } else {
      SettingRow(settings: settings, descriptor: descriptor)
    }
  }

  private var openModeRow: some View {
    SettingsCardRow(title: "打开视频时", detail: "视频在哪里开始播放。", controlWidth: SettingsForm.choiceWidth) {
      SettingsMenuPicker(
        options: MacOpenMode.allCases.map { (value: $0, title: $0.title) },
        selection: Binding(get: { MacOpenMode(settings.values) }, set: { mode in
          for (key, value) in mode.values { settings.set(key, value) }
        }))
    }
  }

  private var playlistEndRow: some View {
    let enabled = settings.values.bool(.autoNext)
    return SettingsCardRow(title: "列表播完后",
      detail: enabled ? "当前列表结束后是直接停止，还是继续播放相关推荐。"
        : "需先开启「\(SettingsDependency.title(.autoNext))」。",
      controlWidth: SettingsForm.choiceWidth) {
      SettingsMenuPicker(
        options: MacPlaylistEndMode.allCases.map { (value: $0, title: $0.title) },
        selection: Binding(get: { MacPlaylistEndMode(settings.values) }, set: { mode in
          for (key, value) in mode.values { settings.set(key, value) }
        }))
    }.disabled(!enabled)
  }

  @ViewBuilder private func trailingRows(_ section: String) -> some View {
    switch (group, section) {
    case (.danmaku, "外观"):
      Hairline().padding(.leading, 14)
      DanmakuAreaRow(model: model)
    case (.danmaku, "显示与屏蔽"):
      Hairline().padding(.leading, 14)
      DanmakuShieldEditor(style: .settings).padding(.vertical, 4)
    case (.playback, "连续播放"):
      Hairline().padding(.leading, 14)
      playlistEndRow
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
          .buttonStyle(AppButtonStyle(size: .small))
          .disabled(!model.canTakeScreenshot || model.screenshotBusy)
      }
    default:
      EmptyView()
    }
  }

  private func footer(_ section: String) -> String? {
    guard group == .interface, section == "导航" else { return nil }
    return "隐藏的项目仍可从菜单栏的「前往」打开。"
  }
}

/// 服务器地址行需要在输入过程中即时显示格式错误，而 `addressInvalid` 发布在
/// `WatchHistoryStore` 上，因此单独观察它并转成 `SettingRow` 的行内错误。
private struct HistoryServerSettingRow: View {
  @ObservedObject var settings: M7SettingsModel
  @ObservedObject var store: WatchHistoryStore
  let descriptor: MacSettingDescriptor

  var body: some View {
    SettingRow(settings: settings, descriptor: descriptor,
      error: settings.values.bool(.historySync) && store.addressInvalid
        ? "地址格式不正确，请输入以 http:// 或 https:// 开头的完整地址。" : nil)
  }
}

/// 设置 › 隐私 › bili-history: the credential never enters the preferences store.
/// 服务器地址与令牌都在「同步 bili-history 观看记录」开启后才可用；连接结果按语气着色。
private struct WatchHistoryTokenRow: View {
  @ObservedObject var store: WatchHistoryStore
  @Environment(\.colorScheme) private var scheme
  @State private var testing = false
  @State private var confirmClear = false

  private var dependencyTitle: String { SettingsDependency.title(.historySync) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingsCardRow(
        title: "服务器访问令牌",
        detail: store.enabled ? "服务器设置了 api_token 时填写；只保存在本机加密存储。"
          : "需先开启「\(dependencyTitle)」。") {
        HStack(spacing: 8) {
          SettingsSecureField(prompt: "API 令牌（可选）", text: Binding(
            get: { store.tokenDraft }, set: { store.setTokenDraft($0) }))
            .frame(width: 168)
          // 地址非法时也要能点：由 testConnection 给出具体原因，而不是静默禁用按钮。
          Button {
            guard !testing else { return }
            testing = true
            Task { await store.testConnection(); testing = false }
          } label: {
            if testing {
              ProgressView().controlSize(.small).frame(width: 60)
            } else {
              Text("测试连接")
            }
          }
          .buttonStyle(AppButtonStyle(size: .small))
          .fixedSize()
          .disabled(testing)
        }
      }
      .disabled(!store.enabled)

      if let status = store.serverStatus {
        SettingsStatusLine(message: status, tone: .warning)
          .padding(.horizontal, 14).padding(.bottom, 10)
      }
      if let status = store.testStatus {
        SettingsStatusLine(message: status, tone: SettingsStatusLine.tone(for: status))
          .padding(.horizontal, 14).padding(.bottom, 10)
      }

      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "本机观看状态缓存", detail: "清除后，再看列表时会重新从服务器读取观看状态和进度。") {
        Button("清除本机缓存") { confirmClear = true }
          .buttonStyle(AppButtonStyle(size: .small))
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
  /// 内联校验或操作错误，显示在说明下方；与依赖禁用提示分开，避免覆盖原始说明。
  var error: String? = nil
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      if !detail.isEmpty {
        Text(detail).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
      if let error {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .medium))
          Text(error).font(Theme.Font.caption).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(Theme.danger(scheme))
      }
    }
  }
}

/// How a number setting reads: 倍速 as 「1.0×」, durations in 秒, volume and opacity in %,
/// cache sizes in MB, matching the titles and notes in the catalog.
struct NumberUnit {
  var symbol = ""
  var scale = 1.0
  var fractionDigits: ClosedRange<Int> = 0...2
  init(_ key: MacSettingKey) {
    switch key {
    case .speed, .temporarySpeed, .danmakuSpeed: symbol = "×"; fractionDigits = 1...2
    case .stepForward, .stepBackward, .cacheSeconds: symbol = "秒"; fractionDigits = 0...0
    case .playerControlBarIdleDelay: symbol = "秒"; fractionDigits = 0...2
    case .liveDanmakuAggregationWindow: symbol = "秒"; fractionDigits = 0...1
    case .liveDanmakuAggregationSimilarity: symbol = "%"; scale = 100; fractionDigits = 0...0
    case .volume, .maxVolume: symbol = "%"; fractionDigits = 0...0
    case .danmakuOpacity: symbol = "%"; scale = 100; fractionDigits = 0...0
    case .danmakuFontSize: symbol = "pt"; fractionDigits = 0...0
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
  var error: String? = nil
  var controlWidth: CGFloat = 260
  let control: Control
  @Environment(\.colorScheme) private var scheme

  init(title: String, detail: String = "", error: String? = nil, controlWidth: CGFloat = 260,
    @ViewBuilder control: () -> Control) {
    self.title = title
    self.detail = detail
    self.error = error
    self.controlWidth = controlWidth
    self.control = control()
  }

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      SettingLabel(title: title, detail: detail, error: error).frame(maxWidth: .infinity, alignment: .leading)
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
  /// 行内校验错误（如服务器地址格式不正确），显示在原始说明下方。
  var error: String? = nil
  private var key: MacSettingKey { descriptor.key }
  private var capabilityReason: String? { settings.reason(descriptor) }
  private var dependency: String? { SettingsDependency.requirement(for: key, values: settings.values) }
  private var isDisabled: Bool { capabilityReason != nil || dependency != nil }
  private var detail: String {
    if let capabilityReason { return "不可用：\(capabilityReason)" }
    if let dependency { return dependency }
    return descriptor.detail
  }

  var body: some View {
    SettingsCardRow(title: descriptor.title, detail: detail,
      error: isDisabled ? nil : error, controlWidth: controlWidth) { control }
      .disabled(isDisabled)
  }

  @ViewBuilder private var control: some View {
    switch descriptor.control {
    case .toggle:
      Toggle("", isOn: Binding(get: { settings.values.bool(key) }, set: { settings.set(key, .bool($0)) }))
        .toggleStyle(.switch).controlSize(.small).labelsHidden()
    case .choice(let choices):
      SettingsMenuPicker(
        options: choices.indices.map { (value: $0, title: choices[$0].title) },
        selection: Binding(
          get: { choices.firstIndex { $0.value == settings.values[key] } ?? 0 },
          set: { settings.set(key, choices[$0].value) }),
        width: SettingsForm.choiceWidth,
        help: descriptor.title)
    case .number(let range, let step):
      let unit = NumberUnit(key)
      // Shown in the unit's scale (opacity as a percentage); stored as the catalog defines it.
      let value = Binding(get: { settings.values.number(key) * unit.scale },
        set: { settings.set(key, .number($0 / unit.scale)) })
      SettingsNumberField(title: descriptor.title, value: value,
        range: range.lowerBound * unit.scale...range.upperBound * unit.scale,
        step: step * unit.scale, unit: unit)
    case .text:
      let binding = Binding(get: { settings.values.text(key) }, set: { settings.set(key, .text($0)) })
      TextField(descriptor.title, text: binding,
        prompt: textPlaceholder.isEmpty ? nil : Text(textPlaceholder))
        .textFieldStyle(AppTextFieldStyle(height: SettingsForm.fieldHeight))
        .labelsHidden()
        .frame(width: SettingsForm.textWidth)
        .help(textHelp)
    case .color:
      HStack(spacing: 8) {
        ColorPicker("", selection: Binding(
          get: { Color(themeHex: settings.values.text(key)) },
          set: { settings.set(key, .text($0.themeHex)) }))
          .labelsHidden().frame(width: 44, height: 24)
        Text(settings.values.text(key)).font(Theme.Font.caption.monospacedDigit())
          .foregroundStyle(Theme.secondaryText(scheme))
      }
    case .directory, .executable:
      HStack(spacing: 8) {
        Text(pathText).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: 150, alignment: .trailing).help(settings.values.text(key))
        Button("选择…") { settings.choosePath(descriptor) }
          .buttonStyle(AppButtonStyle(size: .small))
        if case .directory = descriptor.control {
          Button { settings.openFolder(key) } label: {
            Image(systemName: "folder").font(.system(size: 12))
          }
          .buttonStyle(AppButtonStyle(role: .plain, size: .small, iconOnly: true))
          .disabled(settings.values.text(key).isEmpty).help("在访达中显示")
        }
        if key == .customMpv || key == .customLibMpv {
          Button("使用内置") { settings.set(key, .text("")) }
            .buttonStyle(AppButtonStyle(role: .plain, size: .small))
            .disabled(settings.values.text(key).isEmpty)
        }
      }
    }
  }

  @Environment(\.colorScheme) private var scheme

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

  private var textHelp: String {
    switch key {
    case .downloadNamingTemplate:
      "可用占位符：{up} UP 主、{title} 标题、{bvid} BV 号、{cid} 分 P 编号、{page} 分 P 序号、{date} 投稿日期。未知占位符原样保留；多 P 未写 {page} 时自动补序号。"
    case .historyServer:
      "填写 bili-history 的根地址，例如 http://192.168.1.10:8899；留空则不连接。粘贴在末尾的 /api 会自动去掉。"
    default:
      ""
    }
  }

  private var pathText: String {
    let path = settings.values.text(key)
    if path.isEmpty { return key == .customMpv || key == .customLibMpv ? "内置" : "默认位置" }
    return (path as NSString).abbreviatingWithTildeInPath
  }
}

/// 一个设置项依赖的开关：开关未打开时该行禁用，并在说明里指出需要先开启哪一项，
/// 让层级关系直接可读，而不是把无效选项藏起来或静默忽略。
enum SettingsDependency {
  /// 返回完整的禁用说明（含「需先…」），没有依赖或依赖已满足时为 nil。
  static func requirement(for key: MacSettingKey, values: MacSettings) -> String? {
    switch key {
    case .liveDanmakuAggregationWindow, .liveDanmakuAggregationSimilarity:
      values.bool(.liveDanmakuAggregation) ? nil : "需先开启「\(title(.liveDanmakuAggregation))」。"
    case .speed:
      values.bool(.globalSpeed) ? nil : "需先开启「\(title(.globalSpeed))」。"
    case .historyServer:
      values.bool(.historySync) ? nil : "需先开启「\(title(.historySync))」。"
    case .diskCacheDirectory:
      values.bool(.diskCache) ? nil : "需先开启「\(title(.diskCache))」。"
    case .powerSavingDanmaku60, .powerSavingStrong, .powerSavingLowerQuality:
      (PowerSavingMode(rawValue: values.text(.powerSavingMode)) ?? .auto) == .off
        ? "需先把「\(title(.powerSavingMode))」设为自动或始终。" : nil
    case .skipNextPrompt:
      values.bool(.autoNext) || values.bool(.autoNextPart)
        ? nil : "需先开启「\(title(.autoNext))」或「\(title(.autoNextPart))」。"
    default:
      nil
    }
  }

  static func title(_ key: MacSettingKey) -> String {
    MacSettingsCatalog.descriptor(key).title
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
    SettingsCardRow(title: "显示区域", detail: "滚动和顶部弹幕可以占用的画面高度。",
      controlWidth: SettingsForm.choiceWidth) {
      SettingsMenuPicker(
        options: [(0.25, "四分之一"), (0.5, "半屏"), (1.0, "全屏")],
        selection: Binding(get: { area }, set: { value in
          area = value
          for player in danmakuPlayers(model) { player.setDanmakuArea(value) }
        }))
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
/// Windows original, leads in a card of its own. It is the last section of the continuous page.
private struct AcknowledgementsSection: View {
  @Environment(\.colorScheme) private var scheme
  private var original: Acknowledgement? { Acknowledgements.all.first }
  private var noticesFolder: URL? {
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("ThirdPartyNotices"),
      FileManager.default.fileExists(atPath: url.path) else { return nil }
    return url
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(SettingsPage.acknowledgements.title)
        .font(Theme.Font.title).foregroundStyle(Theme.text(scheme))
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
      .frame(maxWidth: 640, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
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
