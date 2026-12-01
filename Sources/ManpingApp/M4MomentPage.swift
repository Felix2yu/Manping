import AppKit
import ManpingCore
import SwiftUI

struct M4MomentPage: View {
  @ObservedObject var model: AppModel
  @StateObject private var feed: MomentFeedModel
  @StateObject private var comments: M4CommentModel
  @AppStorage("moment.sidebarWidth") private var sidebarWidth = 240.0
  @AppStorage("moment.sidebarHidden") private var sidebarHidden = false
  @State private var commentsPresented = false
  @State private var commentItem: RPCDynamic?
  @State private var commentTask: Task<Void, Never>?
  @State private var loadMoreTask: Task<Void, Never>?
  @State private var viewportReady = false
  @State private var didStart = false
  @State private var position = ScrollPosition(edge: .top)
  @State private var scrollMemory = MomentScrollMemory()
  @State private var restoredOffset: CGPoint?
  @Environment(\.browsingPageActive) private var browsingPageActive
  @Environment(\.colorScheme) private var scheme
  init(model: AppModel) {
    self.model = model
    _feed = StateObject(wrappedValue: MomentFeedModel(model: model))
    _comments = StateObject(wrappedValue: M4CommentModel(model: model))
  }
  var body: some View {
    HStack(spacing: 0) {
      if feed.section == .comprehensive && !sidebarHidden {
        VStack(spacing: 0) {
          sidebar
        }.frame(width: min(400, max(180, sidebarWidth))).transition(.move(edge: .leading).combined(with: .opacity))
        SidebarResizeHandle(width: $sidebarWidth, range: 180...400)
      }
      VStack(spacing: 0) {
        results
        if let error = feed.mutationError {
          InlineErrorText(message: error).padding(.horizontal, Theme.gridPadding).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Hairline() }
        }
      }
    }.foregroundStyle(Theme.text(scheme))
      .pageToolbar(title: "动态", segments: AnyView(sectionTabs),
        refresh: { resetScroll(); closeComments(); Task { await feed.refresh() } }) {
        if feed.section == .comprehensive { SidebarToggleButton(hidden: $sidebarHidden) }
      }
      .overlay {
        if commentsPresented {
          ZStack(alignment: .trailing) {
            Theme.scrim(scheme).opacity(0.4).contentShape(Rectangle()).onTapGesture(perform: closeComments)
            M4CommentPanel(comments: comments, model: model, close: closeComments,
              total: commentItem?.replies, ownerMid: commentItem?.author?.mid).padding(12)
              .transition(.move(edge: .trailing).combined(with: .opacity))
          }
        }
      }
      .animation(.snappy(duration: 0.28), value: commentsPresented)
      .task {
        // 不绑定 id：几何更新会让 `.task(id:)` 重启并取消刚发出的请求。
        while !viewportReady, !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(5))
        }
        guard !Task.isCancelled, !didStart else { return }
        didStart = true
        if restoreCachedFeed() { await feed.activate() } else { await startFeed() }
      }
      .onChange(of: model.browsingReloadToken) { _, _ in
        guard viewportReady else { return }
        Task { await startFeed() }
      }
      .onChange(of: browsingPageActive) { _, active in
        if active { Task { await feed.activate() } }
        else { feed.suspend(); closeComments() }
      }
      .onChange(of: feed.identityVersion) { _, _ in closeComments() }
      .onDisappear {
        if case .overlay = model.browsingPage {
          // 打开 UP 主等上层页面：保留现场，返回时直接恢复。
          feed.suspend()
          model.momentFeedCache = feed.makeSnapshot(scrollOffset: scrollMemory.offset)
        } else {
          // 换到另一个根页面：这是重新进入，下一次应当正常加载。
          feed.cancel()
        }
        closeComments()
      }
      .onExitCommand(perform: browsingPageActive ? { if commentsPresented { closeComments() } } : nil)
      .performanceScrollProbe(page: PerformanceOptions.scrollPage ?? "")
  }
  private func restoreCachedFeed() -> Bool {
    guard let cached = model.momentFeedCache else { return false }
    model.momentFeedCache = nil
    feed.restore(cached)
    scrollMemory.offset = cached.scrollOffset
    restoredOffset = cached.scrollOffset
    return true
  }
  private func resetScroll() {
    position.scrollTo(y: 0); scrollMemory.offset = nil; restoredOffset = nil
  }
  private func startFeed() async {
    resetScroll()
    await feed.start(section: fixtureLaunchTarget == nil ? nil : .comprehensive)
    if PerformanceOptions.scrollPage == "moment" {
      PerformanceRun.log("PERF moment feed items=\(feed.items.count) error=\(feed.error ?? "none")")
    }
    if fixtureLaunchTarget == "moment:comments", let first = feed.items.first {
      openComments(first)
    }
  }
  private var sectionTabs: some View {
    SegmentedTabs(options: MomentFeedSection.allCases.map { ($0, $0.rawValue) }, selection: Binding(
      get: { feed.section }, set: { section in
        resetScroll(); closeComments()
        Task { await feed.select(section: section) }
      }))
  }
  private var sidebar: some View {
    ScrollView {
      VStack(spacing: 2) {
        Button { closeComments(); Task { await feed.selectUser(nil) } } label: {
          HStack(spacing: 10) {
            Image(systemName: "square.stack").font(.system(size: 13)).frame(width: 24)
            Text("全部动态").font(Theme.Font.body)
            Spacer()
          }.padding(.horizontal, 10).frame(height: 38)
        }.buttonStyle(SidebarRowStyle(selected: feed.selectedUserID == nil))
        ForEach(feed.users) { user in
          Button { closeComments(); Task { await feed.selectUser(user.id) } } label: {
            HStack(spacing: 10) {
              CachedImage(url: user.avatar).frame(width: 24, height: 24).clipShape(Circle())
              Text(user.name).font(Theme.Font.body).lineLimit(1)
              Spacer(minLength: 4)
              if user.hasUnread && !feed.readUsers.contains(user.id) { Circle().fill(Theme.live).frame(width: 7, height: 7) }
            }.padding(.horizontal, 10).frame(height: 38)
          }.buttonStyle(SidebarRowStyle(selected: feed.selectedUserID == user.id))
        }
      }.padding(.horizontal, 10).padding(.bottom, 12)
    }
  }
  private var results: some View {
    GeometryReader { _ in
      resultsContent
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
          feed.updateViewport(size)
          if !viewportReady { viewportReady = true }
        }
    }
  }
  private var resultsContent: some View {
    Group {
      if feed.items.isEmpty && feed.loading {
        PageStateView(.loading, title: "正在加载动态…")
      } else if feed.items.isEmpty, let error = feed.error {
        PageStateView(.error, title: "没能加载动态", message: error,
          icon: errorRequiresLogin(error) ? "person.crop.circle.badge.exclamationmark" : "wifi.exclamationmark",
          actionTitle: errorRequiresLogin(error) ? "去登录" : "重试") {
          if errorRequiresLogin(error) { model.showingLogin = true }
          else { Task { await feed.loadNext() } }
        }
      } else if feed.items.isEmpty {
        PageStateView(title: "动态是空的", message: "关注的 UP 主发布新内容后会出现在这里。", icon: "person.2")
      } else {
        ScrollView {
          if feed.section == .video {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: MomentVideoGridMetrics.minimumWidth), spacing: Theme.gridSpacing)], spacing: Theme.gridSpacing) {
              ForEach(feed.items, id: \.id) { item in
                MomentVideoCard(item: item, feed: feed, model: model) { openComments(item) }
              }
            }.padding(Theme.gridPadding).performanceScrollTarget(target: PerformanceOptions.scrollPage ?? "")
          } else {
            LazyVStack(spacing: 12) {
              ForEach(feed.items, id: \.id) { item in
                MomentFullCard(item: item, feed: feed, model: model) { openComments(item) }
              }
            }.frame(maxWidth: 760).padding(Theme.gridPadding).frame(maxWidth: .infinity)
              .performanceScrollTarget(target: PerformanceOptions.scrollPage ?? "")
          }
          if let error = feed.error {
            PageStateView(.error, title: "没能加载更多动态", message: error, actionTitle: "重试") { Task { await feed.loadNext() } }
          } else if feed.loading || feed.hasMore {
            LoadMoreFooter(isLoading: feed.loading, autoLoad: false, hasMore: feed.hasMore, load: loadMore)
          }
          MomentScrollOffsetApplier(offset: restoredOffset) { restoredOffset = nil }
            .frame(width: 0, height: 0)
        }.scrollPosition($position)
          .prefetchOnScroll(enabled: feed.hasMore && feed.error == nil && loadMoreTask == nil,
            loadOnEnable: false, load: loadMore)
          .onScrollGeometryChange(for: CGPoint.self) { geometry in
            geometry.contentOffset
          } action: { _, new in
            guard browsingPageActive else { return }
            scrollMemory.offset = new
          }
          .onChange(of: browsingPageActive) { _, active in
            if active, let offset = scrollMemory.offset {
              position.scrollTo(x: offset.x, y: offset.y)
            }
          }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  private func loadMore() {
    guard loadMoreTask == nil else { return }
    loadMoreTask = Task {
      await feed.loadNext()
      loadMoreTask = nil
    }
  }
  private func openComments(_ item: RPCDynamic) {
    guard let target = M4CommentTarget(dynamic: item) else { return }
    commentTask?.cancel(); commentItem = item; commentsPresented = true
    commentTask = Task { await comments.select(target) }
  }
  private func closeComments() {
    commentTask?.cancel(); commentTask = nil; comments.cancel(); commentsPresented = false; commentItem = nil
  }
  private var fixtureLaunchTarget: String? {
    if PerformanceOptions.scrollPage == "moment-all" { return "moment:all" }
    #if DEBUG
    guard model.usesUIFixtures else { return nil }
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--ui-page"), arguments.indices.contains(index + 1),
      ["moment:all", "moment:comments"].contains(arguments[index + 1]) else { return nil }
    return arguments[index + 1]
    #else
    return nil
    #endif
  }
}

/// `ScrollPosition.scrollTo(x:y:)` 在页面刚被重建时会被初始布局覆盖；这里在 SwiftUI
/// 完成装配后直接把宿主 NSScrollView 放回离开前的偏移。只应用一次。
private struct MomentScrollOffsetApplier: NSViewRepresentable {
  let offset: CGPoint?
  let onApplied: @MainActor () -> Void

  final class Coordinator { var applied = false }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
  func updateNSView(_ view: NSView, context: Context) {
    guard let offset, !context.coordinator.applied else { return }
    context.coordinator.applied = true
    DispatchQueue.main.async {
      var candidate: NSView? = view
      while let current = candidate {
        if let scroll = current as? NSScrollView {
          scroll.contentView.scroll(to: offset)
          scroll.reflectScrolledClipView(scroll.contentView)
          onApplied()
          return
        }
        candidate = current.superview
      }
    }
  }
}

@MainActor private final class MomentScrollMemory {
  var offset: CGPoint?
}
