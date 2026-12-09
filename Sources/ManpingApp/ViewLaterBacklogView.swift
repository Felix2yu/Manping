import AppKit
import ManpingCore
import SwiftUI

/// 稍后再看 › 待看冷库.
///
/// A dense triage list, not a card grid: every row carries its state, how long it has
/// been waiting, whether it was already played, and how many times the server had to
/// rotate it. The actions run on the server (which holds the account cookies), so a
/// row changing here never means a half-applied write.
struct ViewLaterBacklogView: View {
  @ObservedObject var model: ViewLaterBacklogModel
  @ObservedObject var app: AppModel
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(spacing: 0) {
      if model.unsupported {
        PageStateView(title: "bili-history 还没有待看冷库",
          message: "升级服务器到带冷库的版本后，超出一千条的待看视频会以台账的形式出现在这里。",
          icon: "arrow.up.circle", actionTitle: "重试") { Task { await model.refresh() } }
      } else {
        if let stats = model.stats {
          ViewLaterBacklogCapacityStrip(stats: stats)
        }
        filterBar
        notices
        if model.isSyncing { syncBar }
        content
      }
    }
    .foregroundStyle(Theme.text(scheme))
    .sheet(item: $model.sheet) { sheet in
      switch sheet {
      case .meta(let item):
        ViewLaterBacklogMetaSheet(item: item,
          save: { tags, note in await model.saveMeta(item, tags: tags, note: note) },
          dismiss: { model.sheet = nil })
      case .importLinks:
        ViewLaterBacklogImportSheet(text: $model.importText, busy: model.isImporting,
          submit: { await model.importLinks() }, dismiss: { model.sheet = nil })
      }
    }
  }

  private var filterBar: some View {
    PageFilterBar {
      HStack(spacing: 6) {
        ForEach(ViewLaterBacklogFilter.allCases) { value in
          Button(value.title) { Task { await model.setFilter(value) } }
            .buttonStyle(ChipStyle(selected: model.filter == value))
            .disabled(model.isBusy || model.isLoading)
            .accessibilityAddTraits(model.filter == value ? .isSelected : [])
        }
      }.layoutPriority(1)
      if model.isEmptyBecauseOfCriteria {
        Button { Task { await model.clearCriteria() } } label: {
          Label("清除条件", systemImage: "xmark.circle")
        }.buttonStyle(AppButtonStyle(size: .toolbar, iconOnly: true))
          .help("清除关键词与状态条件").accessibilityLabel("清除条件")
      }
      Spacer(minLength: 8)
      TextField("搜索标题、UP 主、标签、备注", text: $model.keyword, prompt: Text("搜索标题、UP 主、标签、备注"))
        .labelsHidden().textFieldStyle(AppTextFieldStyle(height: Theme.toolbarControlHeight))
        .frame(width: 190)
        .onSubmit { Task { await model.search() } }
        .disabled(model.isBusy)
      Menu {
        Picker("排序", selection: Binding(
          get: { model.sort }, set: { value in Task { await model.setSort(value) } })) {
          ForEach(ViewLaterBacklogSort.allCases) { value in
            Text(value.title).tag(value)
          }
        }.pickerStyle(.inline)
      } label: {
        MenuLabel(title: model.sort == .recentlyAdded ? "排序" : model.sort.title)
      }.appMenuStyle(toolbar: true).disabled(model.isBusy || model.isEmpty)
        .help("台账在服务器上排序，翻页也保持同一顺序")
    }
  }

  @ViewBuilder private var notices: some View {
    if let error = model.actionError, !error.isEmpty {
      noticeBar(text: error, danger: true, dismiss: model.dismissActionError)
    } else if let notice = model.notice, !notice.isEmpty {
      noticeBar(text: notice, danger: false, dismiss: model.dismissNotice)
    }
  }

  private func noticeBar(text: String, danger: Bool, dismiss: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      if danger { InlineErrorText(message: text) }
      else {
        Label(text, systemImage: "checkmark.circle").font(Theme.Font.caption)
          .foregroundStyle(Theme.secondaryText(scheme)).lineLimit(2)
      }
      Spacer(minLength: 8)
      Button(action: dismiss) { Image(systemName: "xmark") }
        .buttonStyle(AppButtonStyle(role: .plain, size: .small, iconOnly: true))
        .help("关闭提示").accessibilityLabel("关闭提示")
    }.padding(.horizontal, Theme.gridPadding).padding(.vertical, 8)
      .background(danger ? Theme.danger(scheme).opacity(0.08) : Theme.fill(scheme))
  }

  private var syncBar: some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text("正在同步官方列表并按下限腾位…（服务器每分钟只处理有限条，可能要等一会儿）")
        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme)).lineLimit(2)
      Spacer(minLength: 8)
    }.padding(.horizontal, Theme.gridPadding).padding(.vertical, 8)
  }

  @ViewBuilder private var content: some View {
    if model.items.isEmpty {
      if model.isLoading {
        PageStateView(.loading, title: "正在读取待看台账…")
      } else if let error = model.error, !error.isEmpty {
        PageStateView(.error, title: "没能读取待看台账", message: error, icon: "wifi.exclamationmark") {
          Task { await model.refresh() }
        }
      } else if model.isEmptyBecauseOfCriteria {
        PageStateView(title: "没有匹配的视频", message: "换个关键词，或把状态切回「全部」试试。",
          icon: "line.3.horizontal.decrease", actionTitle: "清除条件") { Task { await model.clearCriteria() } }
      } else {
        PageStateView(title: "冷库还是空的",
          message: "官方列表超过水位后，自动腾出的视频会落进这里，之后一直可以搜回来。",
          icon: "archivebox", actionTitle: "刷新") { Task { await model.refresh() } }
      }
    } else {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(model.items) { item in
            ViewLaterBacklogRow(item: item,
              busy: model.busyBVID == item.bvid,
              open: { app.open(item.video) },
              restore: { Task { await model.restore(item) } },
              evict: { Task { await model.evict(item) } },
              consume: { Task { await model.consume(item) } },
              pin: { Task { await model.togglePin(item) } },
              edit: { model.beginEditing(item) })
            if item.id != model.items.last?.id { Hairline() }
          }
          if let error = model.error, !error.isEmpty {
            VStack(spacing: 8) {
              InlineErrorText(message: error)
              Button("重试") { Task { await model.loadNext() } }.buttonStyle(AppButtonStyle(size: .small))
            }.padding(16)
          } else if model.hasMore {
            LoadMoreFooter(isLoading: model.isLoading, autoLoad: true) { Task { await model.loadNext() } }
          }
        }.performanceScrollTarget(target: "watchlater-backlog")
      }
      .performanceScrollProbe(page: "watchlater-backlog")
      .prefetchOnScroll(enabled: model.hasMore && !model.isLoading && !model.isBusy && model.error == nil) {
        Task { await model.loadNext() }
      }
    }
  }
}

// MARK: - 容量条

/// Where the official list sits inside its fixed 1000-item quota, with the two
/// watermarks marked: above the high one the server starts moving videos out, and
/// it stops at the low one.
private struct ViewLaterBacklogCapacityStrip: View {
  let stats: ViewLaterBacklogStats
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: 14) {
      HStack(spacing: 8) {
        Text("热区").font(Theme.Font.caption2.weight(.semibold)).foregroundStyle(Theme.tertiaryText(scheme))
        Text(verbatim: "\(stats.hotCount) / \(stats.capacity)")
          .font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.text(scheme))
        ViewLaterCapacityBar(stats: stats)
      }
      .help("官方稍后再看最多 \(stats.capacity) 条；超过 \(stats.highWatermark) 时腾到 \(stats.lowWatermark)")
      metric("冷库", stats.coldCount, tint: Theme.accentText(scheme))
      metric("已看完", stats.consumedCount, tint: nil)
      metric("台账", stats.total, tint: nil)
      Spacer(minLength: 8)
      if stats.pendingEvict > 0 {
        Label("待腾出 \(stats.pendingEvict)", systemImage: "arrow.down.to.line")
          .font(Theme.Font.caption2).foregroundStyle(Theme.warning(scheme))
          .help("超过水位但还没腾出的条数；服务器会按日上限分批处理")
      }
      Text(stats.modeTitle).font(Theme.Font.caption2.weight(.medium))
        .foregroundStyle(Theme.secondaryText(scheme))
        .padding(.horizontal, 8).frame(height: 20)
        .background(Theme.fill(scheme), in: Capsule())
        .help(stats.disabled ? "冷库与腾位已关闭" : "当前维护模式：\(stats.modeTitle)")
    }
    .padding(.horizontal, Theme.gridPadding).frame(height: 42)
    .overlay(alignment: .bottom) {
      Hairline()
    }
  }

  private func metric(_ label: String, _ value: Int, tint: Color?) -> some View {
    HStack(spacing: 4) {
      Text(label).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
      Text(verbatim: "\(value)").font(Theme.Font.caption.monospacedDigit())
        .foregroundStyle(tint ?? Theme.text(scheme))
    }
  }
}

private struct ViewLaterCapacityBar: View {
  let stats: ViewLaterBacklogStats
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let height = proxy.size.height
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.fill(scheme))
        Capsule()
          .fill(stats.hotCount >= stats.highWatermark ? Theme.warning(scheme) : Theme.accent)
          .frame(width: max(2, width * stats.fill))
        ForEach([stats.highFill, stats.lowFill], id: \.self) { mark in
          Rectangle().fill(Theme.tertiaryText(scheme).opacity(0.6))
            .frame(width: 1, height: height + 3)
            .offset(x: min(width - 1, max(0, width * mark - 0.5)))
        }
      }
    }.frame(width: 150, height: 5)
  }
}

// MARK: - 行

private struct ViewLaterBacklogRow: View {
  let item: ViewLaterBacklogItem
  let busy: Bool
  let open: () -> Void
  let restore: () -> Void
  let evict: () -> Void
  let consume: () -> Void
  let pin: () -> Void
  let edit: () -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      cover
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(item.title).font(Theme.Font.body).lineLimit(1)
            .foregroundStyle(item.isPlayable ? Theme.text(scheme) : Theme.secondaryText(scheme))
          if item.isPinned {
            Image(systemName: "pin.fill").font(.system(size: 9))
              .foregroundStyle(Theme.accentText(scheme)).help("已置顶：自动腾位会跳过")
          }
        }
        metaLine
        if !item.tags.isEmpty || !item.note.isEmpty { tagsLine }
      }
      Spacer(minLength: 8)
      actions
    }
    .padding(.horizontal, Theme.gridPadding).padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(hovering ? Theme.fill(scheme) : Color.clear)
    .contentShape(Rectangle())
    .onHover { value in
      if hovering != value { hovering = value }
    }
    .onTapGesture { if !busy, item.isPlayable { open() } }
    .contextMenu { menu }
    .help(helpText)
  }

  private var cover: some View {
    ZStack(alignment: .bottomTrailing) {
      CachedImage(url: URL(string: item.pic))
        .frame(width: 104, height: 58)
        .overlay {
          if item.state == .unavailable {
            Rectangle().fill(.black.opacity(0.5))
              .overlay(Image(systemName: "xmark.circle").font(.system(size: 16)).foregroundStyle(.white.opacity(0.85)))
          }
        }
      if item.duration > 0 { MediaBadge(text: VideoCover.durationText(item.duration)).padding(4) }
    }
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
    .overlay(alignment: .bottomLeading) {
      if item.fraction > 0 {
        GeometryReader { proxy in
          Rectangle().fill(Theme.accent)
            .frame(width: proxy.size.width * item.fraction, height: 2)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }.frame(height: 58).allowsHitTesting(false)
      }
    }
    .opacity(item.state == .consumed ? 0.75 : 1)
  }

  private var metaLine: some View {
    HStack(spacing: 6) {
      ViewLaterBacklogStateBadge(state: item.state, title: item.stateTitle)
      if !item.ownerName.isEmpty {
        Text(item.ownerName).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .lineLimit(1).frame(maxWidth: 160, alignment: .leading)
      }
      dot
      Text(VideoCard.addedText(item.addedAt)).font(Theme.Font.caption2)
        .foregroundStyle(Theme.tertiaryText(scheme))
      if item.fraction > 0, !item.finished {
        dot
        Text("看过 \(Int(item.fraction * 100))%")
          .font(Theme.Font.caption2.monospacedDigit()).foregroundStyle(Theme.tertiaryText(scheme))
      }
      if item.restoreCount > 0 {
        dot
        Text("补回 \(item.restoreCount) 次").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
      }
      if item.evictCount > 0 {
        dot
        Text("腾出 \(item.evictCount) 次").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
      }
    }
  }

  private var dot: some View {
    Text("·").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme).opacity(0.7))
  }

  private var tagsLine: some View {
    HStack(spacing: 8) {
      if !item.tags.isEmpty {
        Label(item.tags, systemImage: "tag").font(Theme.Font.caption2)
          .foregroundStyle(Theme.secondaryText(scheme)).lineLimit(1)
      }
      if !item.note.isEmpty {
        Text(item.note).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
          .lineLimit(1).truncationMode(.tail)
      }
    }
  }

  @ViewBuilder private var actions: some View {
    HStack(spacing: 6) {
      if busy {
        ProgressView().controlSize(.small)
      } else {
        if item.inHotList {
          rowButton("移出", icon: "arrow.down.to.line", help: "移出官方列表，腾出一条名额并留在冷库", action: evict)
        } else if item.state != .unavailable, item.state != .consumed {
          rowButton("补回", icon: "arrow.uturn.backward", help: "加回官方稍后再看；名额不足时先替它腾一条", action: restore)
        }
      }
      Menu {
        menu
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
      }
      .menuStyle(.button).buttonStyle(AppButtonStyle(role: .plain, size: .small, iconOnly: true))
        .menuIndicator(.hidden).fixedSize()
        .help("更多操作").accessibilityLabel("更多操作")
    }
    .opacity(hovering || busy ? 1 : 0.55)
  }

  private func rowButton(_ title: String, icon: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title, systemImage: icon)
    }.buttonStyle(AppButtonStyle(size: .small)).help(help)
      .accessibilityLabel(title)
  }

  @ViewBuilder private var menu: some View {
    if item.state == .hot {
      Button { evict() } label: { Label("移出官方列表", systemImage: "arrow.down.to.line") }
    } else if item.state != .unavailable, item.state != .consumed {
      Button { restore() } label: { Label("补回官方列表", systemImage: "arrow.uturn.backward") }
    }
    if item.state != .consumed {
      Button { consume() } label: { Label("标记已看完", systemImage: "checkmark.circle") }
    }
    Button { pin() } label: {
      Label(item.isPinned ? "取消置顶" : "置顶（腾位时跳过）", systemImage: item.isPinned ? "pin.slash" : "pin")
    }
    Button { edit() } label: { Label("编辑标签与备注", systemImage: "text.badge.plus") }
    Divider()
    if item.isPlayable {
      Button { open() } label: { Label("打开视频", systemImage: "play.rectangle") }
    }
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(item.bvid, forType: .string)
    } label: { Label("复制 BV 号", systemImage: "doc.on.doc") }
    if let url = URL(string: item.link), !item.link.isEmpty {
      Button { ExternalWebLink.open(url) } label: {
        Label("在浏览器打开", systemImage: "safari")
      }
    }
  }

  private var helpText: String {
    var lines = [item.title]
    if !item.tags.isEmpty { lines.append("标签：\(item.tags)") }
    if !item.note.isEmpty { lines.append("备注：\(item.note)") }
    if !item.stateReason.isEmpty { lines.append("台账原因：\(item.stateReason)") }
    if item.state == .unavailable { lines.append("服务器已确认这个视频失效，补回没有意义。") }
    return lines.joined(separator: "\n")
  }
}

private struct ViewLaterBacklogStateBadge: View {
  let state: ViewLaterBacklogState?
  let title: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(title)
      .font(Theme.Font.caption2.weight(.semibold))
      .foregroundStyle(foreground)
      .padding(.horizontal, 6).frame(height: 17)
      .background(background, in: RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous))
  }

  private var foreground: Color {
    switch state {
    case .hot: Theme.accentText(scheme)
    case .cold: Theme.secondaryText(scheme)
    case .consumed: Theme.success(scheme)
    case .unavailable: Theme.danger(scheme)
    case .dropped, .removedExternal: Theme.tertiaryText(scheme)
    case nil: Theme.secondaryText(scheme)
    }
  }

  private var background: Color {
    switch state {
    case .hot: Theme.selectedFill(scheme)
    case .cold: Theme.fill(scheme)
    case .consumed: Theme.success(scheme).opacity(scheme == .dark ? 0.16 : 0.12)
    case .unavailable: Theme.danger(scheme).opacity(scheme == .dark ? 0.16 : 0.10)
    case .dropped, .removedExternal, nil: Theme.fill(scheme)
    }
  }
}

// MARK: - 弹窗

private struct ViewLaterBacklogMetaSheet: View {
  let item: ViewLaterBacklogItem
  let save: (String, String) async -> String?
  let dismiss: () -> Void
  @State private var tags: String
  @State private var note: String
  @State private var saving = false
  @State private var error: String?
  @Environment(\.colorScheme) private var scheme

  init(item: ViewLaterBacklogItem, save: @escaping (String, String) async -> String?,
    dismiss: @escaping () -> Void)
  {
    self.item = item
    self.save = save
    self.dismiss = dismiss
    _tags = State(initialValue: item.tags)
    _note = State(initialValue: item.note)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("标签与备注").font(Theme.Font.headline)
        Text(item.title).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme)).lineLimit(2)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("标签").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
        TextField("例如：教程, 待复习", text: $tags)
          .textFieldStyle(AppTextFieldStyle()).disabled(saving)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("备注").font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
        TextField("例如：等周末有空再看", text: $note, axis: .vertical)
          .textFieldStyle(AppTextFieldStyle(height: 64)).lineLimit(2...4).disabled(saving)
      }
      Text("标签和备注只存在你自己的台账里，可以用搜索框找到。")
        .font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
      if let error { InlineErrorText(message: error) }
      HStack {
        Spacer()
        Button("取消", action: dismiss).buttonStyle(AppButtonStyle(size: .small))
          .keyboardShortcut(.cancelAction).disabled(saving)
        Button("保存") {
          Task {
            saving = true; error = nil
            let failure = await save(tags, note)
            saving = false; error = failure
          }
        }.buttonStyle(AppButtonStyle(role: .primary, size: .small))
          .keyboardShortcut(.defaultAction).disabled(saving)
      }
    }
    .padding(20).frame(width: 420)
    .background(Theme.card(scheme))
  }
}

private struct ViewLaterBacklogImportSheet: View {
  @Binding var text: String
  let busy: Bool
  let submit: () async -> String?
  let dismiss: () -> Void
  @State private var error: String?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("粘贴导入").font(Theme.Font.headline)
        Text("一行一个链接，或直接粘贴分享文案；服务器会识别其中的 BV 号。库存还有名额时会同时加进官方列表。")
          .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
      TextField("https://www.bilibili.com/video/BV…", text: $text, axis: .vertical)
        .textFieldStyle(AppTextFieldStyle(height: 96)).lineLimit(3...6).disabled(busy)
      if let error { InlineErrorText(message: error) }
      HStack {
        Spacer()
        Button("取消", action: dismiss).buttonStyle(AppButtonStyle(size: .small))
          .keyboardShortcut(.cancelAction).disabled(busy)
        Button {
          Task {
            error = nil
            error = await submit()
          }
        } label: {
          if busy { ProgressView().controlSize(.small) } else { Text("导入") }
        }.buttonStyle(AppButtonStyle(role: .primary, size: .small))
          .keyboardShortcut(.defaultAction).disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20).frame(width: 460)
    .background(Theme.card(scheme))
  }
}
