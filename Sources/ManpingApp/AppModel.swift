import AppKit
import Combine
import ImageIO
import ManpingCore
import SwiftUI
import VideoToolbox
import WebKit

@MainActor final class AppModel: ObservableObject {
  // Source: ViewModels/Core/NavigationViewModel.cs:225,252 at UI 896a062.
  enum Page: String, CaseIterable {
    case popular = "流行"
    case moment = "动态"
    case video = "视频"
    case live = "直播"
    case anime = "动漫"
    case cinema = "影视"
    case article = "文章"
    case message = "消息"
    case downloads = "下载"
    /// The name shown in the sidebar, toolbar and menus (the raw values are the original names).
    var title: String {
      switch self {
      case .popular: "首页"
      case .moment: "动态"
      case .video: "分区"
      case .live: "直播"
      case .anime: "番剧"
      case .cinema: "影视"
      case .article: "专栏"
      case .message: "消息"
      case .downloads: "下载"
      }
    }
    var symbol: String {
      switch self {
      case .popular: "house"
      case .moment: "person.2"
      case .video: "square.grid.2x2"
      case .live: "dot.radiowaves.left.and.right"
      case .anime: "sparkles.tv"
      case .cinema: "film"
      case .article: "doc.richtext"
      case .message: "bubble.left.and.bubble.right"
      case .downloads: "arrow.down.circle"
      }
    }
    /// The sidebar switch in 设置 › 通用 › 侧边栏项目, for the pages that have one.
    var visibilityKey: MacSettingKey? {
      switch self {
      case .popular: .navPopular
      case .moment: .navMoment
      case .video: .navVideo
      case .live: .navLive
      case .anime: .navAnime
      case .cinema: .navCinema
      case .article: .navArticle
      case .message, .downloads: nil
      }
    }
  }
  /// A sidebar item: a top-level page, or one of the library lists that live on the overlay stack.
  enum Destination: Hashable {
    case page(Page)
    case favorites, viewLater, history
    /// 发现 (⌘1–⌘6) and 我的 (⌥⌘1–⌥⌘6), in sidebar and 前往 menu order.
    static let discover: [Destination] = [
      .page(.popular), .page(.video), .page(.live), .page(.anime), .page(.cinema), .page(.article),
    ]
    static let mine: [Destination] = [
      .page(.moment), .favorites, .viewLater, .history, .page(.downloads), .page(.message),
    ]
    var title: String {
      switch self {
      case .page(let page): page.title
      case .favorites: "收藏"
      case .viewLater: "稍后再看"
      case .history: "历史记录"
      }
    }
    var symbol: String {
      switch self {
      case .page(let page): page.symbol
      case .favorites: "star"
      case .viewLater: "clock"
      case .history: "clock.arrow.circlepath"
      }
    }
    var route: OverlayRoute? {
      switch self {
      case .page: nil
      case .favorites: .favorites
      case .viewLater: .viewLater
      case .history: .history
      }
    }
  }
  struct PartitionRequest: Equatable {
    let tid: Int
    let revision = UUID()
  }
  @Published var partitionRequest: PartitionRequest?
  enum PopularTab: String, CaseIterable {
    case recommended = "推荐"
    case popular = "热门"
    case ranking = "排行榜"
  }
  enum OverlayRoute: Hashable {
    case search(String)
    case video(String)
    case userSpace(Int64)
    case favorites
    case viewLater
    case history
    case following(Int64)
    case followers(Int64)
    case pgc(PGCSelection)
    case article(Int64)
    case live(Int64)
  }
  struct RegionalSearchRequest {
    let route: OverlayRoute
    let keyword: String
    let revision = UUID()
  }
  @Published var regionalSearchRequest: RegionalSearchRequest?
  private var launchOwnPage: String?
  private var launchPGCSelection: PGCSelection?
  @Published private(set) var pgcPlayback: PGCPlaybackModel?
  @Published private(set) var livePlayback: LivePlaybackModel?
  /// AI presets, conversations (ai.sqlite) and panels; created at launch (`initialize`) or on
  /// first use.
  var ai: AIRuntime {
    if let aiRuntime { return aiRuntime }
    let runtime = AIRuntime(app: self)
    aiRuntime = runtime
    return runtime
  }
  /// Nil until `ai` is first used, so quitting never creates ai.sqlite just to close it.
  private var aiRuntime: AIRuntime?
  /// 只看 3 分钟 依次播放, independent of the AI panel and of the window showing the picture.
  let clipPlayback = ClipPlaybackController()
  /// User-created local timestamps and notes, separate from chapters and AI citations.
  let playbackBookmarks: PlaybackBookmarkStore
  @Published var bookmarkNotice: String?
  @Published private(set) var playbackBookmarkMediaKey: PlaybackBookmarkMediaKey?
  @Published private(set) var bookmarksForCurrentMedia: [PlaybackBookmark] = []
  private var bookmarkPlayer: PlayerModel?
  /// Amber marks on the progress bar for the answer the AI panel shows.
  @Published var aiTimelineMarks: AITimelineMarks?
  private var launchLiveRoom: Int64?
  /// A video, an episode or a live room is open (in this window or the detached one).
  var hasPlayback: Bool { selected != nil || pgcPlayback != nil || livePlayback != nil }
  /// The picture plays in the mini window or the standalone window, not in the main window.
  var playbackElsewhere: Bool { compactPlayer || playbackDetached }
  /// The main window moved on to other pages while playback continues in the mini window or
  /// the standalone window. The player's route is then off the stack; returning the picture to
  /// the main window puts it back on top.
  @Published private(set) var browsingBesidePlayback = false
  /// The main window shows the playback page or, during mini playback, its placeholder.
  var mainShowsPlayer: Bool { hasPlayback && !browsingBesidePlayback && !pausedBrowsing.isBrowsing }
  @Published private(set) var pausedBrowsing = PlaybackBrowsingState()
  private var browsingBinding: PlaybackBrowsingState.Binding {
    .init(
      player: player.playbackIdentity, media: sessionMediaKey, generation: clipGeneration,
      epoch: accountDisplayIdentity?.epoch ?? 0, revision: accountDisplayIdentity?.revision ?? 0)
  }
  private func beginPausedBrowsing() {
    guard selected != nil, !playbackElsewhere else { return }
    // Browsing is a newer user choice than the open's not-yet-applied default placement.
    pendingOpenMode = nil
    let effects = pausedBrowsing.enter(
      binding: browsingBinding, depth: overlays.count, playing: player.playbackIntended)
    if effects.cancelNextPlayback { cancelNextPlayback() }
    clipPlayback.stop(.stopped)
    if effects.pause { player.suspendForBrowsing() }
  }
  private func resumeVisiblePlayback(revealing: Bool = false) {
    if (revealing || deferredVideoRetry != nil) && pausedBrowsing.isBrowsing
      && pausedBrowsing.suspension == nil
    {
      pausedBrowsing.reset()
      player.finishBrowsing(resume: false)
      retryDeferredVideo(resume: false)
      return
    }
    let visible = currentOverlay == playbackRoute
    guard
      let resume = pausedBrowsing.returnToPlayback(
        binding: browsingBinding,
        depth: overlays.count, playbackVisible: visible)
    else { return }
    player.finishBrowsing(resume: resume)
    retryDeferredVideo(resume: resume)
  }
  /// Explicit media-key Play returns to the current video before enabling playback.
  private func revealAndPlay() {
    guard selected != nil else { return }
    if pausedBrowsing.isBrowsing {
      if let index = overlays.lastIndex(where: Self.isPlayerRoute) {
        overlays = Array(overlays.prefix(index + 1))
      } else if let route = playbackRoute {
        overlays.append(route)
      }
      pausedBrowsing.reset()
      forwardRoutes = []
    }
    player.finishBrowsing(resume: true)
    retryDeferredVideo(resume: true)
  }
  /// User-requested placement ends suspended browsing and resumes only the captured intent.
  private func finishBrowsingForPlacement() {
    guard pausedBrowsing.isBrowsing else { return }
    let resume =
      pausedBrowsing.presentationChanged(.externalWindow, binding: browsingBinding) ?? false
    player.finishBrowsing(resume: resume)
    retryDeferredVideo(resume: resume, preservingOverlay: true)
    browsingBesidePlayback = currentOverlay != playbackRoute
  }
  /// The selection the open episode page was opened with (its route and its page key).
  @Published private(set) var pgcSelection: PGCSelection?
  static func isPlayerRoute(_ route: OverlayRoute) -> Bool {
    switch route {
    case .video, .pgc, .live: true
    default: false
    }
  }
  /// The route of what is playing now.
  private var playbackRoute: OverlayRoute? {
    if let livePlayback { return .live(livePlayback.roomID) }
    if pgcPlayback != nil, let pgcSelection { return .pgc(pgcSelection) }
    if selected != nil { return .video(sessionMediaKey) }
    return nil
  }
  /// UGC main-window navigation keeps the engine/reporter and removes its surface. onDisappear
  /// cancels page-local work only; returning reattaches the parked render layer without loadfile.
  /// Window table: suspended -> mini/detached ends browsing, retains the original play intent;
  /// returning/closing external windows restores the playback page. Native fullscreen keeps
  /// the overlay paused; the explicit player-fullscreen action returns to playback first.
  /// PGC/live keep their old close-on-main-navigation behavior; external playback keeps going.
  private func leavePlaybackPage() {
    guard hasPlayback else { return }
    if playbackElsewhere {
      browsingBesidePlayback = true
      overlays.removeAll(where: Self.isPlayerRoute)
    } else if selected != nil {
      beginPausedBrowsing()
    } else {
      closePlayer()
    }
  }
  /// The picture came back to the main window: show its page again.
  private func restorePlaybackPage() {
    guard browsingBesidePlayback, !playbackElsewhere else { return }
    browsingBesidePlayback = false
    guard hasPlayback, let route = playbackRoute else { return }
    overlays.removeAll(where: Self.isPlayerRoute)
    overlays.append(route)
  }
  @Published private(set) var pgcFavoriteIntent: (cinema: Bool, revision: UUID)?
  @Published var page: Page = .popular
  @Published var popularTab: PopularTab = .popular
  @Published var overlays: [OverlayRoute] = [] {
    didSet {
      // Going somewhere new (a longer stack that was not a step forward) ends the forward history.
      if !steppingForward, overlays.count > oldValue.count { forwardRoutes = [] }
    }
  }
  /// Routes left with 返回, newest last; 前进 (⌘]) reopens them, including a parked UGC player.
  @Published private(set) var forwardRoutes: [OverlayRoute] = []
  private var steppingForward = false
  @Published var search = ""
  @Published var searchFocusRequest = 0
  /// 热搜 (⌘K): bumped to open the trending list under the toolbar search box.
  @Published var hotSearchRequest = 0
  /// Mirrors 设置 › 外观; `M7SettingsModel` owns the stored value (`applySettings` sets this).
  @Published var theme: AppTheme =
    AppTheme(
      rawValue: PerformanceEnvironment.defaults.string(forKey: MacSettingKey.theme.rawValue) ?? "")
    ?? .system
  var canGoBack: Bool { !overlays.isEmpty }
  var canGoForward: Bool { !forwardRoutes.isEmpty }
  var currentOverlay: OverlayRoute? { overlays.last }
  enum BrowsingPage: Hashable {
    case root(Page)
    case overlay(OverlayRoute, depth: Int)
  }
  /// Player routes never own retained browsing state, nor count toward its stack position.
  /// Removing a parked player when opening another video must not recreate its source page.
  var browsingPage: BrowsingPage {
    let routes = overlays.filter { !Self.isPlayerRoute($0) }
    if let route = routes.last { return .overlay(route, depth: routes.count) }
    return .root(page)
  }
  var browsingPageActive: Bool {
    !mainShowsPlayer && !(currentOverlay.map(Self.isPlayerRoute) ?? false)
  }
  /// The sidebar item the current screen belongs to.
  var currentDestination: Destination {
    for route in overlays.reversed() {
      switch route {
      case .favorites: return .favorites
      case .viewLater: return .viewLater
      case .history: return .history
      default: continue
      }
    }
    return .page(page)
  }
  /// The toolbar title when the page does not name itself.
  var toolbarTitle: String {
    switch currentOverlay {
    case .search(let term): term.isEmpty ? "搜索" : term
    case .favorites: "收藏"
    case .viewLater: "稍后再看"
    case .history: "历史记录"
    case .userSpace: "UP 主空间"
    case .following: "关注"
    case .followers: "粉丝"
    case .article: "专栏"
    case .video, .pgc, .live: ""
    case nil: page.title
    }
  }
  @Published var error: String?
  @Published var selected: Video?
  @Published var manifest: PlaybackManifest?
  @Published var videoDetails: VideoDetails?
  /// When the next item starts. Published once per prompt; the prompt view animates the
  /// remaining time itself, so the countdown no longer re-renders the app ten times a second.
  @Published private(set) var nextPlaybackDeadline: Date?
  private var endPrompted = false
  private var nextPlaybackTask: Task<Void, Never>?
  @Published var refreshToken = 0
  /// 只有显式刷新/换页才递增。返回上层页面时 `goBack()` 仍会推进 `refreshToken`，
  /// 但动态页不能因此丢掉刚恢复的列表与浏览位置。
  @Published var browsingReloadToken = 0
  /// 离开动态页时留下的现场；仅用于从上层页面返回，换页或主动刷新会清掉。
  var momentFeedCache: MomentFeedSnapshot?
  @Published var playbackPreferences = PlaybackPreferences(
    codec: PlaybackCodec(
      rawValue: PerformanceEnvironment.defaults.string(forKey: "preferredCodec") ?? "h264")
      ?? .h264,
    quality: PerformanceEnvironment.defaults.object(forKey: "preferredVideoQuality") as? Int,
    lastQuality: PerformanceEnvironment.defaults.object(forKey: "lastVideoQuality") as? Int,
    qualityCeiling: LowDataPolicy.qualityCeiling(MacSettings.load(from: PerformanceEnvironment.defaults),
      systemLowData: SystemNetworkState.shared.lowDataMode),
    codecOrder: LowDataPolicy.codecOrder(MacSettings.load(from: PerformanceEnvironment.defaults),
      systemLowData: SystemNetworkState.shared.lowDataMode),
    avoidP2P: PerformanceEnvironment.defaults.bool(forKey: "playWithoutP2P"),
    audio: PlaybackAudioPreference(
      rawValue: PerformanceEnvironment.defaults.string(forKey: "Manping.audioQuality") ?? "")
      ?? .auto,
    audioCeiling: LowDataPolicy.audioCeiling(MacSettings.load(from: PerformanceEnvironment.defaults),
      systemLowData: SystemNetworkState.shared.lowDataMode),
    audioStreamID: PerformanceEnvironment.defaults.string(forKey: "Manping.selectedAudioStreamID"))
  {
    // Codec, quality and P2P mirror settings that `M7SettingsModel` stores; only the last
    // chosen quality and audio stream are this model's own preferences.
    didSet {
      if playbackPreferences.lastQuality != oldValue.lastQuality {
        PerformanceEnvironment.defaults.set(
          playbackPreferences.lastQuality, forKey: "lastVideoQuality")
      }
      if playbackPreferences.audioStreamID != oldValue.audioStreamID {
        PerformanceEnvironment.defaults.set(
          playbackPreferences.audioStreamID, forKey: "Manping.selectedAudioStreamID")
      }
    }
  }
  @Published private(set) var selectedStream: MediaStream? {
    didSet { if selectedStream != nil { updateMiniPlayerAspect() } }
  }
  @Published private(set) var selectedAudio: MediaStream?
  /// `--ui-page settings…`: the settings window opens on this category after launch.
  var launchSettingsGroup: MacSettingGroup?
  /// `--ui-page settings:playerbar`: the settings window on 控制条.
  var launchSettingsPlayerBar = false
  var launchSettingsFilters = false
  var launchVideoTab: String?
  @Published var player = PlayerModel()
  /// CDN selection, multi-node relay, stall recovery and smart cache for every playback.
  let cdn = CDNController()
  /// Proxy / VPN path shared by the API (region unlock) and the CDN relay (proxied routes).
  let proxy = ProxyRuntime()
  private(set) lazy var proxyTransport = ProxyAuthTransport(runtime: proxy)
  let proxySettingsModel = ProxySettingsModel()
  /// Debug playback reports exercise real playback but must never write to the account.
  private static let writesHistory = !ProcessInfo.processInfo.arguments.contains(
    "--ui-playback-report")
  private var watchHistoryStorage: WatchHistoryStore?
  private var currentHistoryVideoID: String?
  private var currentHistoryPosition = 0.0
  var watchHistory: WatchHistoryStore {
    get {
      if let watchHistoryStorage { return watchHistoryStorage }
      let store = WatchHistoryStore(fetchOfficial: { [weak self] in
        guard let self, !self.usesUIFixtures else { return [:] }
        return await self.officialWatchRecords()
      })
      store.configure(
        enabled: appSettings.bool(.historySync), baseURL: appSettings.text(.historyServer),
        token: BiliHistoryConfig.readToken())
      watchHistoryStorage = store
      return store
    }
    set { watchHistoryStorage = newValue }
  }
  /// The archive reader: one object for the history page and the AI panel. Built
  /// lazily so a Mac that never configured bili-history pays nothing.
  private var clientHistoryStorage: ClientHistoryService?
  var clientHistory: ClientHistoryService {
    if let clientHistoryStorage { return clientHistoryStorage }
    #if DEBUG
      // `--ui-later-backlog` answers the 冷库 channel itself; a layout probe must never
      // point at a real bili-history server (or need one running).
      if DebugUIFixtures.laterBacklog || DebugUIFixtures.laterBacklogSelection {
        let service = ClientHistoryService(
          baseURL: "https://fixture.invalid", token: "",
          transport: { try await DebugUIFixtures.laterBacklogResponse($0) })
        clientHistoryStorage = service
        return service
      }
    #endif
    let service = ClientHistoryService(
      baseURL: appSettings.text(.historyServer), token: BiliHistoryConfig.readToken())
    clientHistoryStorage = service
    return service
  }
  /// True when 归档 may be offered at all. The same switch that allows the cover
  /// marks also allows the archive reads, so turning bili-history off really off
  /// stops every request to that server.
  var hasArchiveServer: Bool {
    #if DEBUG
      if DebugUIFixtures.laterBacklog || DebugUIFixtures.laterBacklogSelection { return true }
    #endif
    return appSettings.bool(.historySync) && clientHistory.isConfigured
  }

  /// One page of the account's own history: bili-history only crawls hourly, this fills the gap.
  private func officialWatchRecords() async -> [String: WatchRecord] {
    guard let rpc = try? standardRPCService() else { return [:] }
    do {
      let page = try await rpc.history(business: "archive", max: 0)
      return OfficialWatchHistory.records(from: page)
    } catch { return [:] }
  }
  private(set) lazy var progressReporter = WatchProgressReporter(
    service: service,
    enabled: { [weak self] in
      guard let self else { return false }
      return Self.writesHistory && !self.usesUIFixtures && self.appSettings.bool(.reportProgress)
    },
    onReport: { [weak self] item, seconds, sessionID in
      guard let self, !self.usesUIFixtures else { return }
      self.watchHistory.report(item, seconds: seconds, sessionID: sessionID)
    })
  private(set) lazy var viewLaterActions = ViewLaterActionsModel(service: service)
  @Published var account = "登录"
  @Published private(set) var fixtureReady = false
  @Published var accountAvatar: URL?
  /// Account level (0–6) for the sidebar account row; nil until the profile loads.
  @Published var accountLevel: Int?
  /// 当前账号的大会员资格；`.inactive` 时点击会员专享视频先给出说明，不直接进入播放页报错。
  @Published private(set) var accountMembership: AccountMembership = .unknown
  /// 因账号暂无会员权限而暂未打开的视频，驱动「会员专享视频」说明弹窗。
  @Published var memberOnlyPrompt: Video?
  @Published private(set) var accountMID: Int64? {
    didSet {
      if oldValue != accountMID {
        currentHistoryVideoID = nil
        currentHistoryPosition = 0
        restartUnreadPolling()
        DanmakuShieldSync.shared.configure(service: service, mid: accountMID)
        followedLiveNow = []
        followedLiveAt = .distantPast
        followedLiveTask?.cancel()
        followedLiveTask = nil
        followedLiveGeneration &+= 1
      }
    }
  }
  private var accountDisplayIdentity: (epoch: UInt64, revision: UInt64)?
  @Published var unreadMessageCount = 0 {
    didSet { if oldValue != unreadMessageCount { updateDockBadge() } }
  }
  @Published private(set) var messageUnreadCounts = MessageUnreadCounts()
  private var unreadTask: Task<Void, Never>?
  private var unreadGeneration = MessageUnreadGeneration()
  private var messageReadOperation: UUID?
  /// Invalidate any in-flight poll before the explicit operation starts.
  func beginMessageReadOperation() -> UUID {
    let token = unreadGeneration.invalidate()
    unreadTask?.cancel()
    unreadTask = nil
    messageReadOperation = token
    return token
  }
  func updateMessageReadOperation(_ token: UUID, unread: MessageUnreadCounts) {
    guard messageReadOperation == token else { return }
    messageUnreadCounts = unread
    unreadMessageCount = Int(min(unread.knownTotal, 9_999))
  }
  func finishMessageReadOperation(_ token: UUID, result: MarkAllMessagesReadResult?) {
    guard messageReadOperation == token else { return }
    if let result { updateMessageReadOperation(token, unread: result.unread) }
    messageReadOperation = nil
    restartUnreadPolling()
  }
  func refreshMessageUnreadCounts() { if messageReadOperation == nil { restartUnreadPolling() } }
  /// Reads unread replies, @, likes and private messages every two minutes while signed in.
  private func restartUnreadPolling() {
    let generation = unreadGeneration.invalidate()
    unreadTask?.cancel()
    unreadTask = nil
    guard accountMID != nil else {
      messageReadOperation = nil
      messageUnreadCounts = MessageUnreadCounts()
      unreadMessageCount = 0
      return
    }
    guard messageReadOperation == nil else { return }
    let service = self.service
    unreadTask = Task { [weak self] in
      while !Task.isCancelled {
        let before = await service.authSnapshot()
        if let unread = try? await service.unreadMessageCounts(expectedIdentity: before) {
          let after = await service.authSnapshot()
          guard let self, !Task.isCancelled, self.unreadGeneration.accepts(generation) else {
            return
          }
          if after.epoch == before.epoch, after.identityRevision == before.identityRevision,
            self.accountMID != nil
          {
            self.messageUnreadCounts = unread
            self.unreadMessageCount = Int(min(unread.knownTotal, 9_999))
          }
        }
        do { try await Task.sleep(for: .seconds(120)) } catch { return }
      }
    }
  }
  /// Dock badge mirrors the sidebar's unread dot (设置 › 通知 › Dock 图标显示未读数).
  func updateDockBadge() {
    let count = appSettings.bool(.dockBadge) ? unreadMessageCount : 0
    NSApp?.dockTile.badgeLabel = count > 0 ? (count > 99 ? "99+" : String(count)) : nil
  }
  @Published private(set) var playbackQueue = VideoPlaybackQueue()
  @Published private(set) var curatedLoading = false
  private var curatedTask: Task<Void, Never>?
  private var curatedGeneration = UUID()
  private var curatedIdentity: PlaybackQueueIdentity?
  private var queueIdentityTask: Task<Void, Never>?
  private var eofObservation: AnyCancellable?
  private var clipGeneration = UUID()
  private var sessionMediaKey = ""
  private var reportIdentity: AuthSnapshot?
  private var queueLoadIdentity: AuthSnapshot?
  #if DEBUG
    var launchCuratedPlaylist = false
    var debugAfterDetails: (() async -> Void)?
    var debugAfterManifest: (() async -> Void)?
    var debugAfterIdentityEvent: ((AuthIdentityEvent) async -> Void)?
    var debugCuratedRequest: Task<Void, Never>? { curatedTask }
    var debugVideoLoadRequest: Task<Void, Never>? { loadTask }
    var debugRequestedStart: Double { currentStartAt }
    func debugSetWatchHistory(_ store: WatchHistoryStore) { watchHistory = store }
    var debugSuppressPlaybackWindows = false
    var debugAllowFixtureQualityChanges = false
    var debugAfterQualityPrepare: (() async -> Void)?
    var debugQualityRequest: Task<Void, Never>?
    var debugHasDeferredVideoRetry: Bool { deferredVideoRetry != nil }
    func debugSetDefaultOpenMode(_ mode: MacOpenMode) {
      for (key, value) in mode.values { _ = appSettings.set(key, value, capabilities: [key]) }
    }
    /// Applies the open's pending placement at the point a successful media load would. Offline
    /// tests never reach `playbackDidLoad`, so without this the placement they are testing is
    /// never applied.
    func debugApplyPendingOpenMode() {
      guard let mode = pendingOpenMode else { return }
      pendingOpenMode = nil
      applyOpenMode(mode)
    }
    func debugRequestNextPlayback() { requestNextPlayback() }
    func debugWaitForIdentity() async {
      while reportIdentity == nil { await Task.yield() }
    }
  #endif
  /// 小窗 is open: the picture lives in the floating mini panel (`MiniPlayerCoordinator`).
  @Published private(set) var compactPlayer = false
  private let miniPlayer = MiniPlayerCoordinator()
  @Published var showingLogin = false {
    didSet {
      writeCaptureState()
      if showingLogin, playbackDetached {
        (NSApp.delegate as? AppDelegate)?.window?.makeKeyAndOrderFront(nil)
      }
    }
  }
  func writeCaptureState() {
    #if DEBUG
      guard AppIdentity.isDebugApp else { return }
      let file = Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent("capture-\(ProcessInfo.processInfo.processIdentifier).state")
      try? (showingLogin ? "blocked" : "ready").write(to: file, atomically: true, encoding: .utf8)
    #endif
  }
  /// The download queue (DownloadCoordinator); the downloads page observes it directly.
  private(set) lazy var downloadQueue = DownloadCoordinator(
    service: service, store: downloadStore,
    records: DebugUIFixtures.enabled ? Self.fixtureDownloads : [], fixtures: usesUIFixtures
  ) { [weak self] in self?.error = $0 }
  var downloads: [DownloadRecord] { downloadQueue.records }
  @Published var showingDownloadOptions = false
  @Published private(set) var appSettings: MacSettings = {
    let settings = MacSettings.load(from: PerformanceEnvironment.defaults)
    ThemePalette.shared.apply(hex: settings.text(.accentColor))
    ImageCache.setLowDataMode(
      LowDataPolicy.enabled(settings, systemLowData: SystemNetworkState.shared.lowDataMode))
    return settings
  }()
  private let scrollAcceleration = M7ScrollAcceleration()
  private let systemMedia = M7SystemMediaController()
  /// Starts from the saved preference: a launch with indexing off must not index (or keep) items.
  lazy var watchActivity: WatchActivity = {
    let activity = WatchActivity()
    activity.indexesSpotlight = appSettings.bool(.spotlightIndex)
    if !activity.indexesSpotlight { activity.clearSpotlight() }
    return activity
  }()
  private var liveMediaSubscription: AnyCancellable?
  private var systemLowDataObservation: AnyCancellable?
  private let playbackWindow = M7PlaybackWindowCoordinator()
  var playbackPageShortcuts: PlaybackPageShortcutActions?
  var shareURLForPlayback: URL? {
    if let playback = pgcPlayback { return playback.episode?.publicURL }
    if let live = livePlayback {
      return live.room?.webURL ?? URL(string: "https://live.bilibili.com/\(live.roomID)")
    }
    guard let selected else { return nil }
    return CardActions.webURL(selected)
  }
  func canPlayAdjacentPart(_ previous: Bool) -> Bool {
    if let playback = pgcPlayback {
      guard let episodes = playback.details?.episodes, let episode = playback.episode,
        let index = episodes.firstIndex(where: { $0.id == episode.id })
      else { return false }
      let target = index + (previous ? -1 : 1)
      return episodes.indices.contains(target)
    }
    return adjacentPart(previous) != nil
  }
  private func adjacentPart(_ previous: Bool) -> VideoPart? {
    guard let details = videoDetails, let selected, details.parts.count > 1 else { return nil }
    guard let index = details.parts.firstIndex(where: { $0.cid == selected.cid }) else {
      return nil
    }
    let target = index + (previous ? -1 : 1)
    return details.parts.indices.contains(target) ? details.parts[target] : nil
  }
  func playAdjacentPart(_ previous: Bool) {
    if let playback = pgcPlayback {
      guard let episodes = playback.details?.episodes, let episode = playback.episode,
        let index = episodes.firstIndex(where: { $0.id == episode.id })
      else { return }
      let target = index + (previous ? -1 : 1)
      guard episodes.indices.contains(target) else { return }
      playback.selectEpisode(episodes[target])
      return
    }
    if let part = adjacentPart(previous) { openPart(part) }
  }
  func cyclePlaybackWindows(from current: NSWindow?) {
    NSApp.activate()
    let windows = [mainWindow, miniPlayer.panel, playbackWindow.window].compactMap { $0 }.filter {
      $0.isVisible
    }
    guard let current, let index = windows.firstIndex(where: { $0 === current }) else {
      if let first = windows.first { first.makeKeyAndOrderFront(nil) }
      return
    }
    windows[(index + 1) % windows.count].makeKeyAndOrderFront(nil)
  }
  /// Brings whichever window shows the player to the front.
  func showPlayer() {
    NSApp.activate()
    if compactPlayer {
      miniPlayer.bringToFront()
    } else if playbackDetached, let window = playbackWindow.window {
      window.makeKeyAndOrderFront(nil)
    } else {
      NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.level == .normal }?
        .makeKeyAndOrderFront(nil)
    }
  }
  /// Followed streamers live right now, for the menu bar item (refreshed at most every 2 min).
  @Published private(set) var followedLiveNow: [LiveRoom] = []
  private var followedLiveAt = Date.distantPast
  private var followedLiveTask: Task<Void, Never>?
  private var followedLiveGeneration = 0
  func refreshFollowedLive() {
    guard !usesUIFixtures, let mid = accountMID, followedLiveTask == nil,
      Date().timeIntervalSince(followedLiveAt) > 120
    else { return }
    let service = self.service
    followedLiveGeneration &+= 1
    let generation = followedLiveGeneration
    followedLiveTask = Task { [weak self] in
      let identity = await service.authSnapshot()
      let page = try? await service.liveFeed(page: 1, expectedIdentity: identity)
      let current = await service.authSnapshot()
      // Only this refresh, for this identity, may publish (an identity change cancels it).
      guard let self, self.followedLiveGeneration == generation else { return }
      self.followedLiveTask = nil
      guard !Task.isCancelled, self.accountMID == mid, let page, current.epoch == identity.epoch,
        current.identityRevision == identity.identityRevision
      else { return }
      self.followedLiveNow = page.following
      self.followedLiveAt = Date()
    }
  }
  @Published private(set) var playbackDetached = false
  /// 独立窗口: the right column (评论, 简介, 播放列表…) shows beside the stage while asked
  /// for; the window always starts edge to edge (纯播放器), so opening or closing playback
  /// resets this instead of carrying the last video's choice over.
  @Published var detachedPanelShown = false
  private var artworkTask: Task<Void, Never>?
  private lazy var notifications = makeNotifications()
  lazy var playbackFeatures: PlaybackFeaturesModel = makePlaybackFeatures()
  private func makePlaybackFeatures() -> PlaybackFeaturesModel {
    PlaybackFeaturesModel(service: service, fixtures: usesUIFixtures)
  }
  lazy var aiConfiguration: AIConfigurationStore = makeAIConfiguration()
  private func makeAIConfiguration() -> AIConfigurationStore {
    usesUIFixtures
      ? AIConfigurationStore.previewFixture() : AIConfigurationStore(chatGPT: ChatGPTPlanAuth())
  }
  lazy var aiPrompts: AIPromptStore = makeAIPrompts()
  private func makeAIPrompts() -> AIPromptStore { AIPromptStore(fixtures: usesUIFixtures) }
  lazy var aiSettings: M8AISettingsModel = makeAISettings()
  private func makeAISettings() -> M8AISettingsModel {
    let settings = M8AISettingsModel(store: aiConfiguration)
    settings.runtime = ai
    return settings
  }
  lazy var settingsModel: M7SettingsModel = makeSettingsModel()
  private func makeSettingsModel() -> M7SettingsModel {
    M7SettingsModel(
      defaults: PerformanceEnvironment.defaults, capabilities: Set(MacSettingKey.allCases),
      apply: { [weak self] in self?.applySettings($0) },
      clearImageCache: { try await ImageCache.shared.clear() },
      takeScreenshot: { [weak self] in self?.takePlayerScreenshot() })
  }
  private func makeNotifications() -> M7NotificationCoordinator {
    let rpc = try? standardRPCService()
    let service = self.service
    return M7NotificationCoordinator(
      fetch: {
        guard let rpc else { throw BiliError.dependency("动态服务初始化失败") }
        let before = await service.authSnapshot()
        let expected = try await service.authorizeAppInteraction(expectedIdentity: before)
        let page = try await rpc.dynamics(.video(offset: "", baseline: ""))
        let current = await service.authSnapshot()
        try Task.checkCancellation()
        guard current.epoch == expected.epoch, current.identityRevision == expected.identityRevision
        else { throw CancellationError() }
        return page.items.compactMap { item in
          switch item.content {
          case .video(let video):
            return M7MomentNotification(
              id: item.id, title: video.title, publisher: item.author?.name ?? "",
              page: "video", mediaID: video.bvid.isEmpty ? "av\(video.aid)" : video.bvid)
          case .episode(let episode):
            guard episode.episodeID > 0 else { return nil }
            return M7MomentNotification(
              id: item.id, title: episode.title, publisher: item.author?.name ?? "",
              page: "episode", mediaID: String(episode.episodeID))
          default: return nil
          }
        }
      },
      liveFetch: {
        // The coordinator only polls with a signed-in identity scope.
        let before = await service.authSnapshot()
        let page = try await service.liveFeed(page: 1, expectedIdentity: before)
        let current = await service.authSnapshot()
        try Task.checkCancellation()
        guard current.epoch == before.epoch, current.identityRevision == before.identityRevision
        else { throw CancellationError() }
        return page.following.map { room in
          M7MomentNotification(
            id: "live-\(room.id)", title: room.title,
            publisher: room.author.isEmpty ? "关注的主播开播了" : "\(room.author) 开播了", page: "live",
            mediaID: String(room.id))
        }
      },
      didOpen: { [weak self] page, id in
        guard let self else { return }
        if page == "live", let room = Int64(id), room > 0 {
          self.openLive(room)
          self.showPlayer()
          return
        }
        if page == "episode", let episode = Int64(id), episode > 0 {
          self.openPGC(PGCSelection(episodeID: episode))
          self.showPlayer()
          return
        }
        if page == "video" {
          if id.hasPrefix("av"), let aid = Int64(id.dropFirst(2)), aid > 0 {
            self.open(Video(bvid: "", title: "视频动态", aid: aid))
          } else if id.hasPrefix("BV") {
            self.open(Video(bvid: id, title: "视频动态"))
          } else {
            return
          }
          self.showPlayer()
        }
      }, report: { [weak self] in self?.error = $0 })
  }
  private func configureNotifications() {
    notifications.configure(
      enabled: appSettings.bool(.notifications),
      momentEnabled: appSettings.bool(.momentNotifications),
      liveEnabled: appSettings.bool(.liveNotifications),
      identityID: accountMID.map(String.init), fixture: usesUIFixtures)
  }
  /// Sidebar items left visible in 设置 › 通用 › 侧边栏项目 (the 前往 menu always lists all of them).
  func visibleDestinations(_ items: [Destination]) -> [Destination] {
    items.filter { item in
      guard case .page(let page) = item, let key = page.visibilityKey else { return true }
      return appSettings.bool(key)
    }
  }
  /// 「我的」组里未登录就无法查看的入口。下载是本地队列，匿名也能打开，不拦。
  func destinationRequiresLogin(_ destination: Destination) -> Bool {
    switch destination {
    case .favorites, .viewLater, .history, .page(.moment), .page(.message): true
    case .page: false
    }
  }
  /// 登录态：凭据恢复后 `account` 立即离开「登录」，比等到资料加载完的 `accountMID` 更早可用，
  /// 避免已登录用户在启动瞬间被误弹登录页。
  var hasAccount: Bool { accountMID != nil || account != "登录" }
  /// Opens a sidebar item: a page, or a library list as the only route on the stack.
  func go(to destination: Destination) {
    if destinationRequiresLogin(destination), !hasAccount {
      showingLogin = true
      return
    }
    switch destination {
    case .page(let page): navigate(to: page)
    default:
      guard let route = destination.route else { return }
      if overlays == [route] { return }
      noteNavigation()
      pgcFavoriteIntent = nil
      cancelCuratedPlaylist()
      if hasPlayback && playbackElsewhere { leavePlaybackPage() } else { closePlayer() }
      overlays = [route]
      forwardRoutes = []
    }
  }
  /// 设置… (⌘,) and every「设置」link open the settings window, optionally on one category.
  func openSettings(_ group: MacSettingGroup? = nil) {
    SettingsWindowController.shared.show(model: self, group: group)
  }
  func openSettings(page: SettingsPage) {
    SettingsWindowController.shared.show(model: self, page: page)
  }
  /// 「更多」 › 自定义控制条…: the settings window on 控制条; playback carries on.
  func openPlayerBarSettings() {
    SettingsWindowController.shared.show(model: self, page: .playerBar)
  }
  private func applySettings(_ settings: MacSettings) {
    let previous = appSettings
    let systemLowData = SystemNetworkState.shared.lowDataMode
    appSettings = settings
    LiveInteractionPreferences.shared.update(settings)
    if previous.bool(.dockBadge) != settings.bool(.dockBadge) { updateDockBadge() }
    watchActivity.indexesSpotlight = settings.bool(.spotlightIndex)
    if previous.bool(.spotlightIndex), !settings.bool(.spotlightIndex) {
      watchActivity.end()
      watchActivity.clearSpotlight()
    }
    watchHistory.configure(
      enabled: settings.bool(.historySync), baseURL: settings.text(.historyServer))
    // The archive client caches the address and token it was built with, so a
    // settings change has to hand out a fresh one on next use.
    clientHistoryStorage = nil
    theme = AppTheme(rawValue: settings.text(.theme)) ?? .system
    ThemePalette.shared.apply(hex: settings.text(.accentColor))
    playbackPreferences.codec = PlaybackCodec(rawValue: settings.text(.codec)) ?? .h264
    playbackPreferences.quality =
      settings.number(.quality) > 0 ? Int(settings.number(.quality)) : nil
    playbackPreferences.qualityCeiling = LowDataPolicy.qualityCeiling(
      settings, systemLowData: systemLowData)
    playbackPreferences.codecOrder = LowDataPolicy.codecOrder(settings, systemLowData: systemLowData)
    // Cover views read this synchronously, so it cannot wait for the actor.
    ImageCache.setLowDataMode(LowDataPolicy.enabled(settings, systemLowData: systemLowData))
    playbackPreferences.avoidP2P = settings.bool(.avoidP2P)
    let audioPreference = PlaybackAudioPreference(rawValue: settings.text(.audioQuality)) ?? .auto
    if playbackPreferences.audio != audioPreference { playbackPreferences.audioStreamID = nil }
    playbackPreferences.audio = audioPreference
    playbackPreferences.audioCeiling = LowDataPolicy.audioCeiling(
      settings, systemLowData: systemLowData)
    pgcPlayback?.updatePreferences(playbackPreferences)
    livePlayback?.applyLowDataMode(settings, systemLowData: systemLowData)
    scrollAcceleration.setEnabled(settings.bool(.scrollAcceleration))
    configureNotifications()
    for target in [player, pgcPlayback?.player].compactMap({ $0 }) {
      Self.configurePlayerPreferences(target, settings: settings, previous: previous)
    }
    if previous.bool(.autoSkipClips) != settings.bool(.autoSkipClips) {
      pgcPlayback?.automaticSkipChanged()
    }
    cdn.apply(settings, systemLowData: systemLowData)
  }

  /// System Low Data Mode is per Wi-Fi network; re-apply settings when it changes so covers,
  /// playback ceilings, CDN probing and the live chat connection follow automatically.
  private func observeSystemLowData() {
    systemLowDataObservation = SystemNetworkState.shared.$lowDataMode
      .dropFirst()
      .removeDuplicates()
      .sink { [weak self] _ in
        guard let self else { return }
        self.applySettings(self.appSettings)
      }
    SystemNetworkState.shared.start()
  }
  static func configurePlayerPreferences(
    _ target: PlayerModel,
    settings: MacSettings = MacSettings.load(from: PerformanceEnvironment.defaults),
    previous: MacSettings? = nil
  ) {
    target.configureRuntime(settings: settings, previous: previous)
    func changed(_ key: MacSettingKey) -> Bool {
      previous == nil || previous?[key] != settings[key]
    }
    if changed(.speed) || changed(.globalSpeed), settings.bool(.globalSpeed) {
      target.speed = settings.number(.speed)
      target.set("speed", String(target.speed))
    }
    // A settings change applies the new default; a (re)load keeps what the user chose this session.
    if changed(.volume) {
      target.volume =
        previous == nil
        ? (PlayerModel.sessionVolume ?? settings.number(.volume)) : settings.number(.volume)
      target.set("volume", String(target.volume))
    }
    if changed(.danmakuEnabled) {
      let value =
        previous == nil
        ? (PlayerModel.sessionComments ?? settings.bool(.danmakuEnabled))
        : settings.bool(.danmakuEnabled)
      if target.commentsEnabled != value { target.commentsEnabled = value }
    }
    for (key, property, value) in [
      (MacSettingKey.decode, "hwdec", settings.text(.decode)),
      (.audioChannels, "audio-channels", settings.text(.audioChannels)),
      (.maxVolume, "volume-max", String(Int(settings.number(.maxVolume)))),
      (.cacheMB, "demuxer-max-bytes", String(Int(settings.number(.cacheMB) * 1024 * 1024))),
      (
        .backCacheMB, "demuxer-max-back-bytes",
        String(Int(settings.number(.backCacheMB) * 1024 * 1024))
      ),
      (.cacheSeconds, "demuxer-readahead-secs", String(settings.number(.cacheSeconds))),
    ] where changed(key) { target.set(property, value) }
  }
  /// The player whose picture a screenshot reads: a live room with a stream, an episode, or a
  /// video. Every 截取画面 entry (player menus, the live page, 播放 › 截取画面, settings) uses it.
  private var screenshotTarget: PlayerModel? {
    guard !usesUIFixtures else { return nil }
    if let livePlayback {
      return livePlayback.stream != nil && !livePlayback.ended ? livePlayback.player : nil
    }
    if let pgcPlayback { return pgcPlayback.episode != nil ? pgcPlayback.player : nil }
    return selected != nil ? player : nil
  }
  var canTakeScreenshot: Bool { screenshotTarget != nil }
  @Published var screenshotNotice: String?
  @Published var actionNotice: String?
  @Published private(set) var screenshotBusy = false
  func takePlayerScreenshot() {
    guard !screenshotBusy else { return }
    guard let target = screenshotTarget else {
      error = "开始播放视频、剧集或直播后才能截取画面。"
      return
    }
    screenshotBusy = true
    screenshotNotice = nil
    error = nil
    let settings = appSettings
    let ext = settings.text(.screenshotFormat)
    let name = "Manping-" + UUID().uuidString + "." + ext
    let path = settings.text(.screenshotDirectory)
    if path.isEmpty {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = name
      panel.begin { [weak self] response in
        guard let self else { return }
        guard response == .OK, let url = panel.url else {
          self.screenshotBusy = false
          return
        }
        self.saveScreenshot(
          from: target, to: url, format: ext, action: settings.text(.screenshotAction))
      }
    } else {
      saveScreenshot(
        from: target, to: URL(fileURLWithPath: path).appendingPathComponent(name),
        format: ext, action: settings.text(.screenshotAction))
    }
  }
  private func saveScreenshot(
    from target: PlayerModel, to url: URL, format ext: String, action: String
  ) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.screenshotBusy = false }
      do {
        if target.usesExternalMpv {
          try? FileManager.default.removeItem(at: url)
          target.command(["screenshot-to-file", url.path, "video"])
          var ready = false
          for _ in 0..<100 {
            try Task.checkCancellation()
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size]
              as? NSNumber,
              size.intValue > 0
            {
              ready = true
              break
            }
            try await Task.sleep(for: .milliseconds(50))
          }
          guard ready else { throw BiliError.dependency("外部 mpv 没有生成截图文件，请检查其保存目录和设置。") }
        } else {
          guard let image = await target.captureFrame() else {
            throw BiliError.dependency("无法读取当前画面；请在视频开始播放后再截图。")
          }
          let type = (ext == "jpg" ? "public.jpeg" : "public.png") as CFString
          guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw BiliError.dependency("无法写入截图文件，请检查保存目录。")
          }
          CGImageDestinationAddImage(
            destination, image,
            ext == "jpg" ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
          guard CGImageDestinationFinalize(destination) else {
            throw BiliError.dependency("无法写入截图文件，请检查保存目录。")
          }
        }
        switch action {
        case "copy":
          guard let image = NSImage(contentsOf: url) else {
            throw BiliError.dependency("截图文件无法读取。")
          }
          NSPasteboard.general.clearContents()
          guard NSPasteboard.general.writeObjects([image]) else {
            throw BiliError.dependency("没能把截图写入剪贴板。")
          }
          self.screenshotNotice = "截图已复制到剪贴板。"
        case "save":
          self.screenshotNotice = "截图已保存：\(url.path)"
        default:
          guard NSWorkspace.shared.open(url) else { throw BiliError.dependency("截图已保存，但没能打开文件。") }
          self.screenshotNotice = "截图已保存并打开：\(url.path)"
        }
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
  @Published var shaderSelections: [String: String] = [:]
  let service: BiliService
  var libraryRPCTransport: (any BiliRPCTransport)?
  var libraryStandardRPC: (any BiliRPCService)?
  var usesUIFixtures: Bool {
    DebugUIFixtures.enabled
  }
  var usesEpisodicFixture: Bool {
    DebugUIFixtures.episodic
  }
  private let authCallbacks = AuthCallbackGate()
  private var accountTask: Task<Void, Never>?
  private var loadTask: Task<Void, Never>?
  private var downloadStore: DownloadStore?
  static var support: URL {
    AppIdentity.applicationSupportDirectory
  }
  static var ffmpeg: URL {
    let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ffmpeg")
    return FileManager.default.fileExists(atPath: bundled.path)
      ? bundled : URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
  }
  private static let fixtureDownloads = [
    DownloadRecord(
      id: "fixture-complete", bvid: "BV1fixture01", title: "山野记录 · 已完成的样本", state: "complete",
      progress: 1, output: "/tmp/Bili Downloads/sample.mp4",
      options: DownloadOptions(cid: 1000, directory: "/tmp/Bili Downloads"),
      createdAt: Date(timeIntervalSince1970: 1_760_000_000),
      completedAt: Date(timeIntervalSince1970: 1_760_003_600)),
    DownloadRecord(
      id: "fixture-interrupted", bvid: "BV1fixture02", title: "城市的声音 · 中断后可恢复",
      state: "interrupted", progress: 0.42, error: "上次运行中断，可恢复下载",
      options: DownloadOptions(cid: 1001, directory: "/tmp/Bili Downloads"),
      createdAt: Date(timeIntervalSince1970: 1_760_010_000)),
    DownloadRecord(
      id: "fixture-failed", bvid: "BV1fixture03", title: "桌面计划 · 磁盘错误样本", state: "failed",
      progress: 0.12, error: "磁盘空间不足，请释放空间后恢复",
      options: DownloadOptions(cid: 1002, directory: "/tmp/Bili Downloads"),
      createdAt: Date(timeIntervalSince1970: 1_760_020_000)),
  ]
  init() {
    defer { observeSystemLowData() }
    let bookmarkStore = (try? PlaybackBookmarkStore.recover()) ?? (try? PlaybackBookmarkStore())
    playbackBookmarks = bookmarkStore ?? (try! PlaybackBookmarkStore(memoryOnly: true))
    if let error = playbackBookmarks.loadError {
      self.error = "书签文件无法读取：\(error.localizedDescription)"
    }
    if DebugUIFixtures.enabled {
      service = BiliService(transport: DebugUITransport(), credentials: DebugUICredentialStore())
      let transport = M3FixtureRPCTransport(richUI: true)
      libraryRPCTransport = transport
      libraryStandardRPC = NativeBiliRPCService(
        auth: service, transport: transport, installationID: "ui-fixture")
      observeQueueIdentity()
      return
    }
    service = BiliService(webDeviceCookies: true)
    // The store exists before anything can touch the lazily created download queue.
    do {
      let store = try DownloadStore(url: Self.support.appendingPathComponent("downloads.sqlite"))
      downloadStore = store
      downloadQueue.records = try store.records()
    } catch { self.error = error.localizedDescription }
    observeQueueIdentity()
    setUpProxy()
  }
  #if DEBUG
    init(
      probeService: BiliService, libraryRPCTransport: BiliRPCTransport? = nil,
      observeIdentity: Bool = true
    ) {
      service = probeService
      self.libraryRPCTransport = libraryRPCTransport
      playbackBookmarks = try! PlaybackBookmarkStore(memoryOnly: true)
      if observeIdentity { observeQueueIdentity() }
    }
  #endif
  // MARK: - Local playback bookmarks

  private var currentBookmarkPlayer: PlayerModel? {
    if livePlayback != nil { return nil }
    return pgcPlayback?.player ?? player
  }

  private var currentBookmarkMedia: PlaybackBookmarkMediaKey? {
    if livePlayback != nil { return nil }
    if let episode = pgcPlayback?.episode {
      return try? PlaybackBookmarkMediaKey(aid: episode.aid, cid: episode.cid, bvid: episode.bvid)
    }
    guard let selected else { return nil }
    return try? PlaybackBookmarkMediaKey(aid: selected.aid, cid: selected.cid, bvid: selected.bvid)
  }

  var currentBookmarkTime: Double {
    guard let player = currentBookmarkPlayer else { return 0 }
    if player === pgcPlayback?.player, pgcPlayback?.usesFixtures == true {
      return pgcPlayback?.fixturePosition ?? 0
    }
    return player.time
  }

  /// Called by both player pages and PGC episode observations; the media bucket and player are
  /// refreshed together so a pending editor can never save against the next episode.
  func refreshPlaybackBookmarks() {
    let targetPlayer = currentBookmarkPlayer
    let targetMedia = currentBookmarkMedia
    if playbackBookmarkMediaKey != targetMedia || targetPlayer !== bookmarkPlayer {
      playbackBookmarkMediaKey = targetMedia
      bookmarksForCurrentMedia = targetMedia.map { playbackBookmarks.bookmarks(for: $0) } ?? []
      bookmarkPlayer = targetPlayer
    } else if let targetMedia {
      bookmarksForCurrentMedia = playbackBookmarks.bookmarks(for: targetMedia)
    }
    bookmarkNotice = nil
  }

  @discardableResult
  func addPlaybackBookmark(at time: Double? = nil, note: String = "") throws -> PlaybackBookmark? {
    guard let media = playbackBookmarkMediaKey else { return nil }
    let seconds = time ?? currentBookmarkTime
    guard seconds.isFinite, seconds >= 0 else { return nil }
    let bookmark = try playbackBookmarks.add(time: seconds, note: note, to: media)
    bookmarksForCurrentMedia = playbackBookmarks.bookmarks(for: media)
    bookmarkNotice = "已添加 \(PlaybackTimeline.format(bookmark.time)) 的书签"
    return bookmark
  }

  @discardableResult
  func updatePlaybackBookmark(id: UUID, time: Double? = nil, note: String? = nil) throws
    -> PlaybackBookmark?
  {
    guard let media = playbackBookmarkMediaKey else { return nil }
    let bookmark = try playbackBookmarks.update(id: id, time: time, note: note, in: media)
    bookmarksForCurrentMedia = playbackBookmarks.bookmarks(for: media)
    bookmarkNotice = "书签已更新"
    return bookmark
  }

  func deletePlaybackBookmark(_ bookmark: PlaybackBookmark) {
    guard let media = playbackBookmarkMediaKey, bookmark.mediaKey == media else { return }
    do {
      try playbackBookmarks.remove(id: bookmark.id, from: media)
      bookmarksForCurrentMedia = playbackBookmarks.bookmarks(for: media)
      bookmarkNotice = "书签已删除"
    } catch { bookmarkNotice = error.localizedDescription }
  }

  func seekToPlaybackBookmark(_ bookmark: PlaybackBookmark) {
    guard bookmark.mediaKey == playbackBookmarkMediaKey else { return }
    seekToPlaybackTime(bookmark.time)
  }

  func seekToPlaybackTime(_ time: Double) {
    guard time.isFinite, time >= 0, let target = currentBookmarkPlayer else { return }
    if target === pgcPlayback?.player {
      pgcPlayback?.seek(time)
    } else {
      target.seek(time)
    }
  }

  func dismissPlaybackBookmarkNotice() { bookmarkNotice = nil }

  func initialize(skipAuthentication: Bool = false) async {
    configureAI()
    // The account's shield list and the user's own rules both re-filter every open player.
    let refreshShields: () -> Void = { [weak self] in
      guard let self else { return }
      for player in [self.player, self.pgcPlayback?.player, self.livePlayback?.player].compactMap({
        $0
      }) {
        player.refreshAccountShield()
      }
    }
    DanmakuShieldSync.shared.onChange = refreshShields
    DanmakuFilterStore.shared.onChange = refreshShields
    // Reads the sync folder shortly after launch, so a change made on another Mac while this one
    // was closed is applied before the user starts fiddling.
    SyncController.shared.attach(model: self)
    // Applies the saved Spotlight preference now (clearing a disabled index left from before).
    if !usesUIFixtures { _ = watchActivity }
    scrollAcceleration.setEnabled(appSettings.bool(.scrollAcceleration))
    if usesUIFixtures {
      try? await service.restoreCookies()
      let identity = await service.authSnapshot()
      accountDisplayIdentity = (epoch: identity.epoch, revision: identity.identityRevision)
      account = "满屏体验官"
      accountAvatar = URL(string: "https://fixture.invalid/avatar/1")
      accountLevel = 6
      accountMembership = .active
      accountMID = M3Fixture.owner
      #if DEBUG
        let fixtureHistory = WatchHistoryStore(cacheURL: nil, outboxURL: nil)
        fixtureHistory.debugSeed(
          Dictionary(
            uniqueKeysWithValues: (0..<24).map { index in
              let bvid = "BV1sample\(String(format: "%03d", index))"
              let finished = index % 8 == 4
              return (
                bvid,
                WatchRecord(
                  bvid: bvid, watched: true, progress: finished ? 180 : 72,
                  duration: 180, finished: finished, viewAt: 1_760_000_000)
              )
            }))
        watchHistoryStorage = fixtureHistory
      #endif
      configureNotifications()
      unreadMessageCount = 3
      fixtureReady = true
      // Read-only pages load in their own structured view task. Avoid cancelling
      // their first fixture load before launch-only section/preview selection.
      if selected != nil { await refresh() }
      return
    }
    // A proxy without a password applies before the first request; one with a password after the
    // credential read below (the same entry as the account).
    let proxySettings = ProxySettings.load(from: PerformanceEnvironment.defaults)
    if proxySettings.kind != .none,
      !Self.proxyNeedsSecret(proxySettings) || Self.debugProxySecret != nil
    {
      _ = await applyProxy(proxySettings, secret: nil, saveSecret: false)
    }
    if skipAuthentication {
      await refresh()
      return
    }
    let generation = authCallbacks.generation
    // Lists start loading anonymously right away; the credential read (which, on the first launch
    // after 0.1.2, moves the Keychain item over and may wait on its prompt) happens off the
    // service actor, then the account is applied.
    refreshToken &+= 1
    // A video requested at launch starts now (anonymously if needed) instead of waiting for
    // the stored credentials; if the identity changes underneath, startVideo reloads it once.
    if let launch = selected, loadTask == nil, !usesUIFixtures {
      startVideo(launch, preservingQueue: false)
    }
    do {
      let service = self.service
      // A logout or new login during the (possibly prompting) credential read makes this stale.
      let before = await service.authSnapshot()
      let stored = try await Task.detached(priority: .userInitiated) {
        try service.loadStoredCredentials()
      }.value
      if Self.proxyNeedsSecret(proxySettings), Self.debugProxySecret == nil {
        _ = await applyProxy(proxySettings, secret: nil, saveSecret: false)
      }
      let applied = try await service.restore(stored, ifUnchangedSince: before)
      guard applied, authCallbacks.accepts(generation) else { return }
      let snapshot = await service.authSnapshot()
      if snapshot.state != .needsLogin {
        await loginCompleted(token: snapshot.epoch)
        // The launch video already failed anonymously: try it once more with the account.
        if let launch = selected, anonymousLoadFailure == clipGeneration, manifest == nil {
          anonymousLoadFailure = nil
          retryVideoForIdentity(launch)
        }
      } else {
        // 明确未登录：列表照常显示会员专享标识，点击时先说明登录要求。
        accountMembership = .inactive
      }
    } catch {
      if authCallbacks.accepts(generation) { self.error = "无法读取本机保存的登录信息，请重新扫码登录" }
    }
    // A video the user opened while credentials were restoring is already loading: refresh the
    // lists only instead of restarting it from the beginning.
    if selected != nil, loadTask != nil || manifest != nil {
      refreshToken &+= 1
    } else {
      await refresh()
    }
  }
  func navigate(to page: Page) {
    noteNavigation()
    // 换到另一个根页面是重新进入，不是从上层页面返回。
    momentFeedCache = nil
    if hasPlayback && playbackElsewhere { leavePlaybackPage() } else { closePlayer() }
    overlays = []
    forwardRoutes = []
    self.page = page
    Task { await refresh() }
  }
  func selectPopularTab(_ tab: PopularTab) {
    popularTab = tab
    Task { await refresh() }
  }
  func showSearch() {
    if case .search = currentOverlay {} else { openOverlay(.search("")) }
    searchFocusRequest += 1
  }
  func submitSearch() {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else {
      showSearch()
      return
    }
    if term.range(of: "^BV[0-9A-Za-z]{10}$", options: .regularExpression) != nil {
      open(Video(bvid: term, title: term))
      return
    }
    if term.lowercased().hasPrefix("av"), let aid = Int64(term.dropFirst(2)), aid > 0 {
      open(Video(bvid: "", title: term, aid: aid))
      return
    }
    if case .search = currentOverlay {
      noteNavigation()
      overlays[overlays.count - 1] = .search(term)
    } else {
      openOverlay(.search(term))
    }
    Task { await refresh() }
  }
  func openOverlay(_ route: OverlayRoute) {
    noteNavigation()
    pgcFavoriteIntent = nil
    cancelCuratedPlaylist()
    leavePlaybackPage()
    overlays.append(route)
  }
  /// Avatars and names on the playback pages (video, 番剧, live room and their comments) open
  /// the space while what is playing moves to the mini window and keeps playing; closing the
  /// mini window brings it back. Without playback in the main window it is a plain open.
  func openSpaceKeepingPlayback(_ mid: Int64) {
    guard mid > 0 else { return }
    if mainShowsPlayer, !playbackElsewhere {
      userPlacedPicture()
      presentMiniPlayer()
    }
    openOverlay(.userSpace(mid))
  }
  func submitRegionalSearch(_ keyword: String) {
    guard let route = currentOverlay else {
      search = keyword
      submitSearch()
      return
    }
    switch route {
    case .userSpace, .history:
      regionalSearchRequest = RegionalSearchRequest(route: route, keyword: keyword)
    default:
      search = keyword
      submitSearch()
    }
  }
  func resolveAccountLaunch() async {
    guard let target = launchOwnPage else { return }
    launchOwnPage = nil
    let snapshot = await service.authSnapshot()
    guard let mid = snapshot.token?.mid, mid > 0 else {
      error = "请先登录，再打开用户列表。"
      return
    }
    accountMID = mid
    switch target {
    case "space": openOverlay(.userSpace(mid))
    case "following": openOverlay(.following(mid))
    case "followers": openOverlay(.followers(mid))
    default: break
    }
  }
  func goBack() {
    noteNavigation()
    guard let route = overlays.last else { return }
    switch route {
    case .video where !playbackElsewhere && selected != nil:
      forwardRoutes.append(route)
      beginPausedBrowsing()
      overlays.removeLast()
      return
    case .video, .pgc, .live:
      if playbackElsewhere { leavePlaybackPage() } else { closePlayer() }
      // The source page is still mounted, with its loaded rows and scroll position intact.
      return
    default:
      forwardRoutes.append(route)
      overlays.removeLast()
    }
    resumeVisiblePlayback()
    // Returning to retained UGC playback must not restart an engine still awaiting its surface.
    if !mainShowsPlayer || selected == nil { Task { await refresh(browsingReload: false) } }
  }
  /// 前进 (⌘]): reopens the route last left with 返回.
  func goForward() {
    guard let route = forwardRoutes.popLast() else { return }
    noteNavigation()
    pgcFavoriteIntent = nil
    cancelCuratedPlaylist()
    if Self.isPlayerRoute(route) {
      guard route == playbackRoute else { return }
      if playbackElsewhere {
        if compactPlayer {
          closeMiniPlayer(activateMain: false)
        } else {
          // 前进到播放页是用户主动把画面带回主窗口，不是关闭独立播放器。
          playbackDetached = false
          playbackWindow.close(showMain: true, notify: false)
          restorePlaybackPage()
          resumeVisiblePlayback(revealing: true)
        }
        return
      }
      steppingForward = true
      overlays.removeAll(where: Self.isPlayerRoute)
      overlays.append(route)
      steppingForward = false
      resumeVisiblePlayback(revealing: true)
      return
    }
    leavePlaybackPage()
    steppingForward = true
    overlays.append(route)
    steppingForward = false
    Task { await refresh() }
  }
  /// `browsingReload` 区分「用户主动刷新/换页」与「返回上一层」：后者只推进通用令牌，
  /// 让保留型页面（动态）恢复离开前的现场，而不是从头加载。
  func refresh(browsingReload: Bool = true) async {
    // While the main window browses beside the mini or standalone window, it refreshes its page.
    if mainShowsPlayer, let pgcPlayback {
      await pgcPlayback.refresh()
      return
    }
    // List refreshes (launch, account restore) must not interrupt a healthy live stream.
    if mainShowsPlayer, let livePlayback {
      livePlayback.refreshIfNeeded()
      return
    }
    if mainShowsPlayer, let selected {
      // A video that is playing keeps playing; ⌘R then only refreshes its side data.
      if manifest != nil, player.error == nil, player.duration > 0 {
        await refreshVideoDetails(selected)
      } else {
        startVideo(selected, preservingQueue: playbackQueue.current?.id == selected.id)
      }
      return
    }
    refreshToken &+= 1
    if browsingReload { browsingReloadToken &+= 1 }
  }
  func standardRPCService() throws -> any BiliRPCService {
    if let libraryStandardRPC { return libraryStandardRPC }
    let installationID = InstallationIdentity.rpc
    let rpc =
      if let libraryRPCTransport {
        NativeBiliRPCService(
          auth: service, transport: libraryRPCTransport, installationID: installationID)
      } else {
        try NativeBiliRPCService(auth: service, installationID: installationID)
      }
    libraryStandardRPC = rpc
    return rpc
  }
  /// Developer launch targets select live requests unless Debug fixtures are explicitly enabled.
  func configureLaunchPage(_ name: String) -> Bool {
    switch name {
    #if DEBUG
      case "curated":
        guard usesUIFixtures else { return false }
        page = .popular
        launchCuratedPlaylist = true
    #endif
    case "popular":
      page = .popular
      popularTab = .popular
    case "recommended":
      page = .popular
      popularTab = .recommended
    case "partitions": page = .video
    case "live": page = .live
    case "anime", "anime:index": page = .anime
    case "cinema", "cinema:tv", "cinema:documentary": page = .cinema
    case "article", "article:ranking", "article:partition": page = .article
    case "messages", "messages:reply", "messages:at", "messages:like", "messages:chat":
      page = .message
    case "moment": page = .moment
    case "moment:all", "moment:comments":
      guard usesUIFixtures else { return false }
      page = .moment
    case "ranking":
      page = .popular
      popularTab = .ranking
    case "search": overlays = [.search("")]
    case "space", "following", "followers": launchOwnPage = name
    case "favorites": overlays = [.favorites]
    case "later": overlays = [.viewLater]
    case "history": overlays = [.history]
    case "settings", "settings:general":
      launchSettingsGroup = .general
    case "settings:ui", "settings:interface", "settings:appearance", "settings:navigation",
      "settings:cache":
      launchSettingsGroup = .interface
    case "settings:playback": launchSettingsGroup = .playback
    case "settings:behavior": launchSettingsGroup = .general
    case "settings:controls", "settings:playerbar":
      launchSettingsGroup = .controls
      launchSettingsPlayerBar = true
    case "settings:filters":
      launchSettingsGroup = .general
      launchSettingsFilters = true
    case "settings:danmaku": launchSettingsGroup = .danmaku
    case "settings:network", "settings:proxy": launchSettingsGroup = .network
    case "settings:download", "settings:screenshot": launchSettingsGroup = .download
    case "settings:notifications": launchSettingsGroup = .notifications
    case "settings:privacy": launchSettingsGroup = .privacy
    case "settings:ai": launchSettingsGroup = .ai
    case "settings:advanced", "settings:mpv", "settings:logging": launchSettingsGroup = .advanced
    case "downloads": page = .downloads
    case "downloads:options":
      guard usesUIFixtures else { return false }
      _ = configureLaunchPage("video:av100")
      showingDownloadOptions = true
    default:
      if name.hasPrefix("article:cv"), let id = Int64(name.dropFirst(10)), id > 0 {
        page = .article
        overlays = [.article(id)]
        return true
      }
      if name.hasPrefix("live:"), let id = Int64(name.dropFirst(5)), id > 0 {
        launchLiveRoom = id
        page = .live
        return true
      }
      if name.hasPrefix("pgc:") {
        let identifier = String(name.dropFirst(4))
        guard identifier.range(of: "^(ss|ep)[1-9][0-9]*$", options: .regularExpression) != nil,
          let id = Int64(identifier.dropFirst(2))
        else { return false }
        launchPGCSelection =
          identifier.hasPrefix("ss") ? PGCSelection(seasonID: id) : PGCSelection(episodeID: id)
        page = .anime
        return true
      }
      if usesUIFixtures && name == "favorites:11" {
        overlays = [.favorites]
        return true
      }
      for (prefix, route) in [("space:", 0), ("following:", 1), ("followers:", 2)] {
        if name.hasPrefix(prefix) {
          guard let mid = Int64(name.dropFirst(prefix.count)), mid > 0 else { return false }
          overlays = [route == 0 ? .userSpace(mid) : route == 1 ? .following(mid) : .followers(mid)]
          return true
        }
      }
      if name.hasPrefix("history:") {
        overlays = [.history]
        regionalSearchRequest = RegionalSearchRequest(
          route: .history, keyword: String(name.dropFirst(8)))
        return true
      }
      if name.hasPrefix("search:") {
        let term = String(name.dropFirst(7))
        guard !term.isEmpty else { return false }
        search = term
        overlays = [.search(term)]
        return true
      }
      guard name.hasPrefix("video:") else { return false }
      let identifier = String(name.dropFirst(6))
      if identifier.range(of: "^BV[0-9A-Za-z]{10}$", options: .regularExpression) != nil {
        selected = Video(bvid: identifier, title: identifier)
      } else if identifier.hasPrefix("av"), let aid = Int64(identifier.dropFirst(2)), aid > 0 {
        selected = Video(bvid: "", title: identifier, aid: aid)
      } else {
        return false
      }
      pendingOpenMode = defaultOpenPlacement
      #if DEBUG
        if DebugUIFixtures.episodic { page = .anime }
      #endif
    }
    return true
  }
  /// Plays a video. `mode` is where it plays this time (a card's 小窗播放 or 在独立窗口播放);
  /// nil uses 设置 › 打开视频时 only while the picture is in the main window. When the mini
  /// window or the standalone window already owns the picture, a plain click keeps it there: the
  /// choice is applied once, for this open, and later items (next part, playlist, related) stay
  /// where the picture is.
  /// A click that only activates a background window (typically returning from the standalone
  /// player) must not start playback too. `ActivationClickGate` decides from the mouse-down; this
  /// reads and consumes that one-shot decision. Programmatic opens have no pending decision.
  private func allowPlaybackFromClick() -> Bool { ActivationClickGate.allowsPlay() }

  func open(_ video: Video) { open(video, mode: nil) }
  func open(_ video: Video, startAt: Double, part: Int? = nil, mode: MacOpenMode? = nil) {
    open(video, startAt: startAt, part: part, mode: mode, useHistory: false)
  }
  private func open(
    _ video: Video, startAt: Double, part: Int? = nil, mode: MacOpenMode? = nil,
    useHistory: Bool
  ) {
    // A click that only activates a background window must not also start the video under the
    // pointer. See ActivationClickGate; keyboard, context-menu and automatic opens are unaffected.
    guard allowPlaybackFromClick() else { return }
    guard !presentMemberOnlyPromptIfNeeded(video) else { return }
    let placement = mode.map { OpenPlacement(mode: $0) } ?? defaultOpenPlacement
    startVideo(video, preservingQueue: false, part: part, startAt: startAt, useHistory: useHistory,
      detachedFromStart: placement.mode == .detached)
    // A plain click (no explicit mode) keeps the picture where it already plays. When the mini
    // window or the standalone window owns it, 设置 › 打开视频时 must not move the new video
    // back to the main window or another window: the current placement stands.
    pendingOpenMode = (mode == nil && playbackElsewhere) ? nil : placement
    // An explicit window opens right away; the media fills it when it loads, leaving the
    // window as it is by then.
    if let mode, [.compact, .detached].contains(mode) {
      applyOpenMode(OpenPlacement(mode: mode))
      pendingOpenMode = OpenPlacement(mode: mode, windowDisplay: nil)
    }
  }
  func open(_ video: Video, mode: MacOpenMode?) {
    open(video, startAt: 0, mode: mode, useHistory: true)
  }
  func resolvePGCLaunch() {
    if let room = launchLiveRoom {
      launchLiveRoom = nil
      openLive(room)
      return
    }
    guard let selection = launchPGCSelection else { return }
    launchPGCSelection = nil
    openPGC(selection)
  }
  /// Opens an episode or a season; its first load applies 设置 › 打开视频时 (no entry offers
  /// another place for episodes).
  func openPGC(_ selection: PGCSelection) {
    guard allowPlaybackFromClick() else { return }
    noteNavigation()
    closePlayer()
    pendingOpenMode = defaultOpenPlacement
    player = PlayerModel()
    player.onReplay = { [weak self] in self?.cancelNextPlayback() }
    Self.configurePlayerPreferences(player, settings: appSettings)
    let playback = PGCPlaybackModel(
      service: service, player: player,
      preferences: playbackPreferences, usesFixtures: usesUIFixtures, cdn: cdn)
    pgcPlayback = playback
    playback.onCodecPicked = { [weak self] stream in self?.persistCodec(for: stream) }
    playback.onPlaybackEnd = { [weak self] in self?.requestNextPlayback() }
    playback.onEpisodeChange = { [weak self] in
      self?.noteNavigation()
      self?.progressReporter.flush()
      self?.cancelNextPlayback()
      self?.clipPlayback.stop(.mediaChanged)
    }
    playback.onMediaReady = { [weak self] in self?.playbackDidLoad() }
    playback.skipNextPrompt = { [weak self] in self?.appSettings.bool(.skipNextPrompt) ?? false }
    // 依次播放 moves the playhead itself: automatic skips wait until it ends.
    playback.automaticSkip = { [weak self] in
      guard let self else { return false }
      return self.appSettings.bool(.autoSkipClips) && !self.clipPlayback.isActive
    }
    // Subtitles and danmaku sending follow the episode wherever the picture is.
    pgcEpisodeObservation = playback.$episode
      .map { EpisodeMedia(aid: $0?.aid, cid: $0?.cid) }
      .removeDuplicates()
      .sink { [weak self] media in self?.playbackFeatures.follow(aid: media.aid, cid: media.cid) }
    pgcSelection = selection
    if defaultOpenPlacement.mode == .detached {
      browsingBesidePlayback = true
    } else {
      overlays.append(.pgc(selection))
    }
    // The model owns the load, so it runs even when the page is not on screen (小窗).
    Task { await playback.ensureLoaded(selection) }
  }
  private struct EpisodeMedia: Equatable {
    let aid: Int64?
    let cid: Int64?
  }
  private var pgcEpisodeObservation: AnyCancellable?
  // MARK: Proxy

  /// Debug builds only: a test password from the environment, never stored.
  private static var debugProxySecret: String? {
    #if DEBUG
      ProcessInfo.processInfo.environment["MANPING_DEBUG_PROXY_SECRET"]
    #else
      nil
    #endif
  }

  private static func proxyNeedsSecret(_ settings: ProxySettings) -> Bool {
    settings.kind == .shadowsocks || (settings.kind == .socks5 && !settings.username.isEmpty)
  }

  private func setUpProxy() {
    let settings = ProxySettings.load(from: PerformanceEnvironment.defaults)
    proxySettingsModel.load(
      settings, hasSecret: false, status: settings.kind == .none ? "未配置" : "等待启动")
    proxySettingsModel.apply = { [weak self] settings, secret, persistSecret in
      // nil is success; only a released model reports an error here.
      guard let self else { return "应用已关闭" }
      return await self.applyProxy(settings, secret: secret, saveSecret: persistSecret)
    }
    proxySettingsModel.test = { [weak self] in
      guard let self else { return (.failure(BiliError.invalidResponse("应用已关闭")), nil) }
      let proxy = self.proxy
      async let proxied: Result<ProxyProbeResult, Error> = {
        do { return .success(try await proxy.probe()) } catch { return .failure(error) }
      }()
      async let direct = try? await proxy.probe(direct: true)
      return (await proxied, await direct)
    }
    proxy.onChange = { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let settings = ProxySettings.load(from: PerformanceEnvironment.defaults)
        self.cdn.configureProxy(settings.isConfigured ? self.proxy : nil, media: settings.media)
        self.proxySettingsModel.setStatus(self.proxy.status.message)
      }
    }
  }

  /// Saves and applies proxy settings. `secret` nil keeps the stored password. Returns an error.
  @discardableResult
  func applyProxy(_ settings: ProxySettings, secret: String?, saveSecret: Bool) async -> String? {
    settings.save(to: PerformanceEnvironment.defaults)
    var resolved = secret
    if saveSecret, let secret {
      do {
        try await Task.detached(priority: .userInitiated) {
          try CredentialStore().saveProxySecret(secret)
        }.value
      } catch { return "无法保存密码：\(error.localizedDescription)" }
    }
    if resolved == nil, let debug = Self.debugProxySecret { resolved = debug }
    if resolved == nil, Self.proxyNeedsSecret(settings) {
      resolved = try? await Task.detached(priority: .userInitiated) {
        try CredentialStore().proxySecret()
      }.value
    }
    var message: String?
    do { try proxy.apply(settings, secret: resolved) } catch {
      message = "代理隧道启动失败（\(error)），稍后会自动重试。"
    }
    await service.setProxy(settings.isConfigured ? proxyTransport : nil, region: settings.region)
    cdn.configureProxy(settings.isConfigured ? proxy : nil, media: settings.media)
    proxySettingsModel.setStatus(proxy.status.message)
    if resolved?.isEmpty == false { proxySettingsModel.secretStored() }
    return message
  }

  /// Changes only the video acceleration mode (the CDN panel's VPN menu).
  func setProxyMediaRoute(_ route: MediaRoute) {
    var settings = ProxySettings.load(from: PerformanceEnvironment.defaults)
    guard settings.media != route else { return }
    settings.media = route
    settings.save(to: PerformanceEnvironment.defaults)
    proxySettingsModel.media = route
    cdn.configureProxy(settings.isConfigured ? proxy : nil, media: route)
  }

  /// Plays a live room in the app. `roomID` may be the short or the real room number. `mode`
  /// is where it plays this time (a card's 小窗播放); without one it plays in the main window.
  func openLive(_ roomID: Int64) { openLive(roomID, mode: nil) }
  func openLive(_ roomID: Int64, mode: MacOpenMode?) {
    guard allowPlaybackFromClick() else { return }
    noteNavigation()
    guard roomID > 0 else { return }
    closePlayer()
    defer { if let mode { applyOpenMode(OpenPlacement(mode: mode)) } }
    player = PlayerModel()
    player.suspendAudioOnly()
    Self.configurePlayerPreferences(player, settings: appSettings)
    let live = LivePlaybackModel(
      roomID: roomID, service: service, player: player,
      preferHEVC: playbackPreferences.codec == .hevc,
      avoidPeerAssisted: playbackPreferences.avoidP2P, usesFixtures: usesUIFixtures)
    livePlayback = live
    if mode == .detached {
      browsingBesidePlayback = true
    } else {
      overlays.append(.live(roomID))
    }
    live.start()
    if !usesUIFixtures { attachLiveSystemMedia(live) }
  }
  /// Control Center, media keys and the lock screen follow the live room once its info loads,
  /// and again whenever the streamer retitles it.
  private func attachLiveSystemMedia(_ live: LivePlaybackModel) {
    liveMediaSubscription = live.$room
      .compactMap { $0 }
      .removeDuplicates { $0.title == $1.title && $0.anchorName == $1.anchorName }
      .sink { [weak self, weak live] room in
        // @Published delivers before storing; act on the next main turn.
        DispatchQueue.main.async {
          guard let self, let live, self.livePlayback === live else { return }
          if let web = URL(string: "https://live.bilibili.com/\(room.roomID)") {
            self.watchActivity.begin(
              .init(
                link: "\(AppIdentity.urlScheme)://live/\(room.roomID)", web: web, title: room.title,
                author: room.anchorName))
          }
          self.systemMedia.attach(
            player: live.player, title: room.title,
            artist: room.anchorName.isEmpty ? "直播" : room.anchorName, live: true, previous: nil,
            next: nil)
          self.artworkTask?.cancel()
          guard let cover = room.cover else { return }
          self.artworkTask = Task { @MainActor [weak self, weak live] in
            guard let image = try? await ImageCache.shared.imageForReader(for: cover),
              !Task.isCancelled,
              let self, let live, self.livePlayback === live
            else { return }
            self.systemMedia.updateArtwork(NSImage(cgImage: image, size: .zero))
          }
        }
      }
  }
  func openWebURL(_ url: URL) { ExternalWebLink.open(url) }
  /// Opens a live room from a card, row or pin: the web page when 「直播间在浏览器打开」 is on, the in-app player otherwise.
  func openLiveRoom(_ roomID: Int64) {
    guard roomID > 0 else { return }
    if appSettings.bool(.liveWebPlayer) {
      if let url = URL(string: "https://live.bilibili.com/\(roomID)") { openWebURL(url) }
    } else {
      openLive(roomID)
    }
  }
  func openPGCFavorites(cinema: Bool) {
    openOverlay(.favorites)
    pgcFavoriteIntent = (cinema, UUID())
  }
  /// Opens a pasted, dropped or `manpingx://` link in the app. Returns false when the text is not
  /// a Bilibili destination, so callers can say so instead of guessing.
  @discardableResult func openLink(_ text: String) -> Bool {
    guard let link = BiliLinkParser.parse(text) else { return false }
    openLink(link)
    return true
  }
  func openLink(_ link: BiliLink) {
    // A newer link supersedes a short link still resolving.
    noteNavigation()
    switch link {
    case .video(let bvid, let part, let startAt):
      open(Video(bvid: bvid, title: "视频"), startAt: startAt ?? 0, part: part)
    case .archive(let aid): open(Video(bvid: "", title: "视频", aid: aid))
    case .episode(let id): openPGC(PGCSelection(episodeID: id))
    case .season(let id): openPGC(PGCSelection(seasonID: id))
    case .live(let room): openLive(room)
    case .article(let id): openOverlay(.article(id))
    case .space(let mid): openOverlay(.userSpace(mid))
    case .search(let query): openOverlay(.search(query))
    case .region(let tid):
      guard let tid = Int(exactly: tid) else { return }
      navigate(to: .video)
      partitionRequest = PartitionRequest(tid: tid)
    case .short(let url):
      // Follow the short link's redirects without cookies; only a bilibili.com target opens,
      // and only if the user has not gone somewhere else in the meantime.
      let origin = navigationGeneration
      linkTask = Task { [weak self] in
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        let response = try? await URLSession.shared.data(for: request).1
        guard let self, !Task.isCancelled, self.navigationGeneration == origin else { return }
        guard let final = response?.url, BiliLinkParser.isBilibili(final),
          let link = BiliLinkParser.parse(final)
        else {
          self.error = "无法解析这个短链接。"
          return
        }
        if case .short = link { return }
        self.openLink(link)
      }
    }
  }
  private var linkTask: Task<Void, Never>?
  /// Bumped by every navigation (pages, overlays, back, videos, parts, episodes, live rooms,
  /// closing the player). A short link resolving in the background opens only if it is unchanged.
  private var navigationGeneration = 0
  private func noteNavigation() {
    navigationGeneration &+= 1
    linkTask?.cancel()
    linkTask = nil
  }
  func open(_ entry: LibraryEntry) {
    switch entry.destination {
    case .video(let video): open(video)
    case .user(let mid): openOverlay(.userSpace(mid))
    case .web(let url): openLibraryURL(url)
    case .unavailable: break
    }
  }
  func openLibraryURL(_ url: URL) {
    if let link = BiliLinkParser.parse(url) {
      if case .short = link { openWebURL(url) } else { openLink(link) }
    } else {
      openWebURL(url)
    }
  }
  /// The clip generation of a launch video whose anonymous load failed (not cancelled).
  private var anonymousLoadFailure: UUID?
  private var deferredVideoRetry:
    (video: Video, generation: UUID, startAt: Double, useHistory: Bool)?
  private var currentStartAt = 0.0
  private var currentUsesHistory = false
  private var requestedPart: Int?
  private func retryVideoForIdentity(_ video: Video) {
    let startAt = currentStartAt
    if pausedBrowsing.isBrowsing {
      pausedBrowsing.invalidate()
      player.suspendForBrowsing()
      deferredVideoRetry = (video, clipGeneration, startAt, currentUsesHistory)
    } else {
      startVideo(
        video, preservingQueue: false, identityRetry: true,
        initiallyPaused: !player.playbackIntended, startAt: startAt, useHistory: currentUsesHistory)
    }
  }
  private func retryDeferredVideo(resume: Bool, preservingOverlay: Bool = false) {
    guard let retry = deferredVideoRetry, retry.generation == clipGeneration else { return }
    let routes = overlays
    let forward = forwardRoutes
    deferredVideoRetry = nil
    startVideo(
      retry.video, preservingQueue: false, identityRetry: true,
      initiallyPaused: !resume, startAt: retry.startAt, useHistory: retry.useHistory)
    if preservingOverlay, let route = playbackRoute {
      var restored = routes.filter { !Self.isPlayerRoute($0) }
      let index = min(
        routes.firstIndex(where: Self.isPlayerRoute) ?? restored.count, restored.count)
      restored.insert(route, at: index)
      overlays = restored
    }
    forwardRoutes = forward.filter { !Self.isPlayerRoute($0) }
  }
  private func rememberHistoryPosition() {
    let time = player.time
    guard currentUsesHistory, let selected, !selected.bvid.isEmpty,
      time.isFinite, time > 0,
      let record = watchHistory.record(selected.bvid), record.progress == Int(time)
    else { return }
    currentHistoryVideoID = selected.id
    currentHistoryPosition = time
    if progressReporter.hasSession(for: selected.id) {
      progressReporter.sendCurrentPosition()
      watchHistory.flushLocal()
    }
  }

  private func currentResumeStart(for video: Video, cid: Int64?, fallback: Double? = nil) -> Double
  {
    let fallback = fallback ?? currentStartAt
    guard currentUsesHistory else { return fallback }
    if video.id == currentHistoryVideoID { return currentHistoryPosition }
    guard !video.watchBVID.isEmpty,
      let record = watchHistory.record(video.watchBVID)
    else { return fallback }
    guard record.watched, !record.finished, record.progress > 0, record.duration > 0,
      record.progress < record.duration
    else { return fallback }
    return Double(record.progress)
  }

  /// 已知当前账号没有大会员资格时，会员专享视频先给出明确说明，不进入播放页再报无权限错误。
  @discardableResult
  private func presentMemberOnlyPromptIfNeeded(_ video: Video) -> Bool {
    guard video.isMemberOnly, accountMembership == .inactive else { return false }
    memberOnlyPrompt = video
    return true
  }
  /// 会员专享视频的播放权限错误换成可执行的说明，其余错误保持原样。
  private func playbackErrorText(_ error: Error, fallback video: Video) -> String {
    let message = error.localizedDescription
    let memberOnly = video.isMemberOnly || videoDetails?.video.isMemberOnly == true
    guard memberOnly,
      ["会员", "大会员", "专享", "付费", "充电", "权限", "购买", "登录"].contains(where: message.contains)
    else { return message }
    return "该视频为会员专享，当前账号没有播放权限。请登录大会员账号或确认会员未过期后再试。"
  }
  @discardableResult
  private func startVideo(
    _ video: Video, preservingQueue: Bool, identityRetry: Bool = false,
    initiallyPaused: Bool = false, part: Int? = nil, startAt: Double = 0, useHistory: Bool = false,
    detachedFromStart: Bool = false
  ) -> Bool {
    if !identityRetry, presentMemberOnlyPromptIfNeeded(video) { return false }
    let requestedStart = startAt.isFinite ? max(0, startAt) : 0
    currentUsesHistory = useHistory
    currentStartAt =
      useHistory
      ? currentResumeStart(for: video, cid: video.cid, fallback: requestedStart) : requestedStart
    if !identityRetry { requestedPart = part }
    let requestedPart = identityRetry ? self.requestedPart : part
    deferredVideoRetry = nil
    cdn.detach()
    noteNavigation()
    clipPlayback.stop(.mediaChanged)
    progressReporter.flush()
    cancelNextPlayback()
    playbackFeatures.shutdown()
    if livePlayback != nil {
      closeMiniPlayer(activateMain: false)
      livePlayback?.shutdown()
      livePlayback = nil
      liveMediaSubscription = nil
      if case .live = overlays.last { overlays.removeLast() }
    }
    if pgcPlayback != nil {
      closeMiniPlayer(activateMain: false)
      pgcEpisodeObservation = nil
      pgcPlayback?.shutdown()
      pgcPlayback = nil
      pgcSelection = nil
      if case .pgc = overlays.last { overlays.removeLast() }
    }
    if !preservingQueue {
      cancelCuratedPlaylist()
      clearPlaybackQueue()
    }
    eofObservation = nil
    clipGeneration = UUID()
    // A new video replaces what plays. When the picture belongs to the standalone window the
    // main window never receives a playback route, so it stays on the list it was showing.
    let playsInStandalone = detachedFromStart || playbackDetached
    browsingBesidePlayback = playsInStandalone
    pausedBrowsing.reset()
    overlays.removeAll(where: Self.isPlayerRoute)
    forwardRoutes.removeAll(where: Self.isPlayerRoute)
    if !playsInStandalone { overlays.append(.video(video.id)) }
    loadTask?.cancel()
    player.shutdown()
    sessionMediaKey = video.id
    player = PlayerModel()
    player.onExplicitPlay = { [weak self] in self?.revealAndPlay() }
    player.onReplay = { [weak self] in self?.cancelNextPlayback() }
    if initiallyPaused { player.set("pause", "yes") }
    Self.configurePlayerPreferences(player, settings: appSettings)
    selected = video
    manifest = nil
    selectedStream = nil
    selectedAudio = nil
    videoDetails = nil
    error = nil
    let loadGeneration = clipGeneration
    let expected = preservingQueue ? queueLoadIdentity : nil
    loadTask = Task {
      do {
        let reportIdentity = await service.authSnapshot()
        try await checkCurrentLoad(loadGeneration, expected: expected)
        var details = try await service.videoDetails(video, expectedIdentity: expected)
          .selectingPart(cid: video.cid)
        if let requestedPart {
          guard let part = details.parts.first(where: { $0.page == requestedPart }) else {
            throw BiliError.invalidResponse("链接指定的分 P 不存在。")
          }
          details = details.selectingPart(cid: part.cid)
        }
        #if DEBUG
          if let debugAfterDetails { await debugAfterDetails() }
        #endif
        try await checkCurrentLoad(loadGeneration, expected: expected)
        selected = details.video
        videoDetails = details
        playbackFeatures.follow(aid: details.video.aid, cid: details.video.cid)
        let streams = try await service.playback(details.video, expectedIdentity: expected)
        #if DEBUG
          if let debugAfterManifest { await debugAfterManifest() }
        #endif
        try await checkCurrentLoad(loadGeneration, expected: expected)
        manifest = streams
        let choice = try PlaybackSelector.select(
          streams, preferences: playbackPreferences,
          supportsHardware: Self.supportsHardware)
        selectedStream = choice.video
        selectedAudio = choice.audio
        if usesUIFixtures {
          player.status = "本地样本 · 不加载在线媒体"
        } else {
          let resumeAt = ContinueWatchingItem.validStart(
            self.currentResumeStart(
              for: details.video, cid: video.cid),
            duration: details.video.duration, cid: video.cid, expectedCID: details.video.cid)
          currentStartAt = resumeAt
          let result = await cdn.prepare(
            video: choice.video, audio: choice.audio, avoidP2P: playbackPreferences.avoidP2P,
            reportFailureTo: player)
          try await checkCurrentLoad(loadGeneration, expected: expected)
          switch result {
          case .prepared(let prepared):
            player.load(
              video: prepared.video, audio: prepared.audio, start: resumeAt,
              paused: !player.playbackIntended)
            Self.configurePlayerPreferences(player)
            await attachCDN(to: player, ticket: prepared.ticket)
            try await checkCurrentLoad(loadGeneration, expected: expected)
          case .superseded, .failed:
            return
          }
        }
        observePlaybackEnd()
        playbackDidLoad(identity: reportIdentity)
        if let cid = details.video.cid {
          do {
            let comments = try await service.comments(cid: cid, expectedIdentity: expected)
            try await checkCurrentLoad(loadGeneration, expected: expected)
            let displayed = DanmakuBatchAggregator.aggregate(
              comments, configuration: .load(from: PerformanceEnvironment.defaults))
            player.loadDanmakuTrack(displayed, raw: comments)
            player.startDanmakuRefresh { try await self.service.comments(cid: cid) }
          } catch is CancellationError { return } catch {
            if (try? await checkCurrentLoad(loadGeneration, expected: expected)) != nil {
              player.status = "没能加载弹幕：\(error.localizedDescription)"
            }
          }
        }
      } catch is CancellationError {
        // An identity change (credentials restored, login sheet opened) cancels in-flight requests
        // without the user leaving the video: reload it once instead of leaving a dead page.
        if !Task.isCancelled, !identityRetry, expected == nil, loadGeneration == clipGeneration,
          manifest == nil
        {
          retryVideoForIdentity(video)
        }
      } catch {
        if (try? await checkCurrentLoad(loadGeneration, expected: expected)) != nil {
          self.error = self.playbackErrorText(error, fallback: video)
          // An anonymous launch load may fail only for lack of the account still being restored.
          if expected == nil, !identityRetry { anonymousLoadFailure = loadGeneration }
        }
      }
    }
    return true
  }
  /// A video that finished loading under the previous identity (for example anonymously, while
  /// credentials were still being read) re-reads its streams; when the new identity unlocks a
  /// better preferred quality, playback switches to it at the current position.
  private func refreshStreamsForIdentity() {
    guard !usesUIFixtures, queueLoadIdentity == nil, manifest != nil, let video = selected,
      let details = videoDetails
    else { return }
    let generation = clipGeneration
    let target = player
    Task { [weak self, weak target] in
      guard let self, let target else { return }
      let identity = await service.authSnapshot()
      do {
        try await checkCurrentLoad(generation, expected: identity)
        let streams = try await service.playback(details.video, expectedIdentity: identity)
        try await checkCurrentLoad(generation, expected: identity)
        guard player === target, selected?.bvid == video.bvid, manifest != nil else { return }
        manifest = streams
        guard let preferred = preferredVideo(streams) else { return }
        let current = selectedStream
        let replacement = streams.video.first { $0.id == current?.id }
        let next =
          current == nil || preferred.quality > current!.quality
          ? preferred : replacement ?? preferred
        let currentAudio = selectedAudio
        selectedAudio =
          streams.audio.first { $0.id == currentAudio?.id }
          ?? (try? PlaybackSelector.select(
            streams, preferences: playbackPreferences, supportsHardware: Self.supportsHardware
          ).audio)
        // The old identity was detached immediately; attach even when quality stays unchanged.
        changeQuality(next, persist: false)
      } catch is CancellationError {
        return
      } catch {
        guard player === target,
          (try? await checkCurrentLoad(generation, expected: identity)) != nil
        else { return }
        target.failPlayback("登录状态已变化，重新获取播放地址失败。请重试。")
      }
    }
  }

  private func refreshVideoDetails(_ video: Video) async {
    let generation = clipGeneration
    do {
      let details = try await service.videoDetails(video).selectingPart(cid: video.cid)
      guard generation == clipGeneration, selected?.bvid == video.bvid else { return }
      videoDetails = details
    } catch is CancellationError {} catch {
      if generation == clipGeneration { self.error = error.localizedDescription }
    }
  }
  private static func supportsHardware(_ codec: PlaybackCodec) -> Bool {
    switch codec {
    case .h264: VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
    case .hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    case .av1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    }
  }
  private func preferredVideo(_ manifest: PlaybackManifest) -> MediaStream? {
    try? PlaybackSelector.select(
      manifest, preferences: playbackPreferences,
      supportsHardware: Self.supportsHardware
    ).video
  }
  func openPart(_ part: VideoPart) {
    noteNavigation()
    clipPlayback.stop(.mediaChanged)
    guard let details = videoDetails else { return }
    cdn.detach()
    progressReporter.flush()
    cancelNextPlayback()
    pausedBrowsing.invalidate()
    eofObservation = nil
    clipGeneration = UUID()
    player.resetPlaybackEnd()
    loadTask?.cancel()
    let source = details.video
    let video = Video(
      bvid: source.bvid, title: source.title, cover: source.cover,
      author: source.author, duration: part.duration, views: source.views, cid: part.cid,
      description: source.description, aid: source.aid, authorID: source.authorID,
      avatar: source.avatar,
      publishedAt: source.publishedAt, subtitle: source.subtitle,
      recommendationReason: source.recommendationReason)
    selected = video
    videoDetails = details.selectingPart(cid: part.cid)
    playbackFeatures.follow(aid: source.aid, cid: part.cid)
    manifest = nil
    selectedStream = nil
    selectedAudio = nil
    error = nil
    player.resetDanmakuTrack()
    let loadGeneration = clipGeneration
    let expected = queueLoadIdentity
    loadTask = Task {
      do {
        let reportIdentity = await service.authSnapshot()
        try await checkCurrentLoad(loadGeneration, expected: expected)
        let streams = try await service.playback(video, expectedIdentity: expected)
        #if DEBUG
          if let debugAfterManifest { await debugAfterManifest() }
        #endif
        try await checkCurrentLoad(loadGeneration, expected: expected)
        manifest = streams
        let choice = try PlaybackSelector.select(
          streams, preferences: playbackPreferences,
          supportsHardware: Self.supportsHardware)
        selectedStream = choice.video
        selectedAudio = choice.audio
        if usesUIFixtures {
          player.status = "本地样本 · 不加载在线媒体"
        } else {
          let result = await cdn.prepare(
            video: choice.video, audio: choice.audio, avoidP2P: playbackPreferences.avoidP2P,
            reportFailureTo: player)
          try await checkCurrentLoad(loadGeneration, expected: expected)
          switch result {
          case .prepared(let prepared):
            player.load(video: prepared.video, audio: prepared.audio)
            Self.configurePlayerPreferences(player)
            await attachCDN(to: player, ticket: prepared.ticket)
            try await checkCurrentLoad(loadGeneration, expected: expected)
          case .superseded, .failed:
            return
          }
        }
        observePlaybackEnd()
        playbackDidLoad(identity: reportIdentity)
        let cid = part.cid
        let lines = try await service.comments(cid: cid, expectedIdentity: expected)
        try await checkCurrentLoad(loadGeneration, expected: expected)
        let displayed = DanmakuBatchAggregator.aggregate(
          lines, configuration: .load(from: PerformanceEnvironment.defaults))
        player.loadDanmakuTrack(displayed, raw: lines)
        player.startDanmakuRefresh { try await self.service.comments(cid: cid) }
      } catch is CancellationError {} catch {
        if (try? await checkCurrentLoad(loadGeneration, expected: expected)) != nil {
          self.error = error.localizedDescription
        }
      }
    }
  }

  func closePlayer() {
    rememberHistoryPosition()
    // First, so closing the mini or standalone window below does not put the page back.
    browsingBesidePlayback = false
    pausedBrowsing.reset()
    deferredVideoRetry = nil
    clipPlayback.stop(.mediaChanged)
    noteNavigation()
    progressReporter.flush()
    cancelNextPlayback()
    playbackFeatures.shutdown()
    artworkTask?.cancel()
    artworkTask = nil
    systemMedia.clear()
    watchActivity.end()
    // The close callback already ends playback, so close without notifying here.
    playbackWindow.close(showMain: true, notify: false)
    playbackDetached = false
    cancelCuratedPlaylist()
    clearPlaybackQueue()
    closeMiniPlayer(activateMain: false)
    pendingOpenMode = nil
    pgcEpisodeObservation = nil
    pgcPlayback?.shutdown()
    pgcPlayback = nil
    pgcSelection = nil
    livePlayback?.shutdown()
    livePlayback = nil
    liveMediaSubscription = nil
    loadTask?.cancel()
    cdn.detach()
    player.shutdown()
    selected = nil
    manifest = nil
    selectedStream = nil
    selectedAudio = nil
    videoDetails = nil
    overlays.removeAll(where: Self.isPlayerRoute)
    forwardRoutes.removeAll(where: Self.isPlayerRoute)
  }
  private func videoNavigation(previous: Bool = false) -> PlaybackNavigationAction {
    guard let details = videoDetails, let current = selected else { return .none }
    let playlist = playbackQueue.current == nil ? nil : playbackQueue.items
    let index = playbackQueue.current == nil ? nil : playbackQueue.index
    if previous {
      return PlaybackNavigation.previous(
        details: details, current: current, playlist: playlist, playlistIndex: index,
        endWithPlaylist: appSettings.bool(.endWithPlaylist),
        autoNextRelated: appSettings.bool(.autoNextRelated))
    }
    return PlaybackNavigation.next(
      details: details, current: current, playlist: playlist, playlistIndex: index,
      endWithPlaylist: appSettings.bool(.endWithPlaylist),
      autoNextRelated: appSettings.bool(.autoNextRelated),
      isRelatedFiltered: { RecommendationFilterStore.shared.filters($0) })
  }
  var canPlayNext: Bool {
    if let pgcPlayback { return pgcPlayback.canPlayNext }
    return videoNavigation() != .none
  }
  var canPlayPrevious: Bool {
    if let playback = pgcPlayback, let episode = playback.episode {
      return !playback.isLoading
        && (playback.details?.episodes.firstIndex(where: { $0.id == episode.id }).map { $0 > 0 }
          ?? false)
    }
    return videoNavigation(previous: true) != .none
  }
  func playNext() {
    cancelNextPlayback()
    if let pgcPlayback {
      pgcPlayback.nextEpisode()
      return
    }
    executeVideoNavigation(videoNavigation())
  }
  func playPrevious() {
    cancelNextPlayback()
    if let playback = pgcPlayback, let episode = playback.episode,
      let episodes = playback.details?.episodes,
      let index = episodes.firstIndex(where: { $0.id == episode.id }), index > 0
    {
      playback.selectEpisode(episodes[index - 1])
      return
    }
    executeVideoNavigation(videoNavigation(previous: true))
  }
  private func executeVideoNavigation(_ action: PlaybackNavigationAction) {
    switch action {
    case .part(let part): openPart(part)
    case .playlistNext:
      if let next = playbackQueue.next() { startVideo(next, preservingQueue: true) }
    case .playlistPrevious:
      if let previous = playbackQueue.previous() { startVideo(previous, preservingQueue: true) }
    case .video(let video): open(video)
    case .none: break
    }
  }
  func playQueueVideo(_ video: Video) {
    guard let selected = playbackQueue.select(id: video.id) else { return }
    startVideo(selected, preservingQueue: true)
  }
  /// Replaces the queue with a collected list and starts its first video. The hand-off is
  /// confirmed after the last wait, so a list whose read was replaced or whose page moved on
  /// meanwhile throws `CancellationError` and changes nothing. Its notice stays beside the
  /// player while this queue plays.
  func openPlaylist(_ handoff: PlaylistHandoff) async throws {
    let current = await service.authSnapshot()
    try handoff.confirm(current: current)
    var queue = VideoPlaybackQueue()
    try queue.replace(handoff.videos, identity: PlaybackQueueIdentity(handoff.identity))
    cancelCuratedPlaylist()
    playbackQueue = queue
    queueLoadIdentity = handoff.identity
    if let first = queue.current, startVideo(first, preservingQueue: true) {
      pendingOpenMode = defaultOpenPlacement
      playbackNotice = handoff.notice
    }
  }
  /// What the playing queue has to say (e.g. its list was cut short). Shown under the player's
  /// controls in the main and standalone windows, never in the mini window; replaced with the
  /// queue and cleared when playback closes.
  @Published private(set) var playbackNotice: String?
  func dismissPlaybackNotice() { playbackNotice = nil }
  func showPlaybackNotice(_ message: String) { playbackNotice = message }
  func playCuratedList() {
    guard !curatedLoading else { return }
    cancelCuratedPlaylist()
    let generation = curatedGeneration
    curatedLoading = true
    error = nil
    curatedTask = Task { [weak self, service] in
      guard let self else { return }
      let snapshot = await service.authSnapshot()
      guard generation == curatedGeneration, !Task.isCancelled else { return }
      curatedIdentity = PlaybackQueueIdentity(snapshot)
      do {
        let videos = RecommendationFilterStore.shared.visibleRecommendations(
          try await service.curatedPlaylist(expectedIdentity: snapshot))
        guard !videos.isEmpty else {
          throw BiliError.invalidResponse("精选视频已被推荐过滤规则隐藏，可在设置 › 推荐过滤中调整。")
        }
        try Task.checkCancellation()
        let current = await service.authSnapshot()
        guard generation == curatedGeneration,
          PlaybackQueueIdentity(current) == PlaybackQueueIdentity(snapshot)
        else { return }
        try playbackQueue.replace(videos, identity: PlaybackQueueIdentity(snapshot))
        queueLoadIdentity = snapshot
        playbackNotice = nil
        curatedLoading = false
        curatedIdentity = nil
        curatedTask = nil
        if let first = playbackQueue.current {
          startVideo(first, preservingQueue: true)
          pendingOpenMode = defaultOpenPlacement
        }
      } catch is CancellationError {
        if generation == curatedGeneration {
          curatedLoading = false
          curatedIdentity = nil
          curatedTask = nil
        }
      } catch {
        if generation == curatedGeneration {
          self.error = error.localizedDescription
          curatedLoading = false
          curatedIdentity = nil
          curatedTask = nil
        }
      }
    }
  }
  func cancelCuratedPlaylist() {
    curatedGeneration = UUID()
    curatedTask?.cancel()
    curatedTask = nil
    curatedLoading = false
    curatedIdentity = nil
  }
  private func clearPlaybackQueue() {
    pausedBrowsing.invalidate()
    queueLoadIdentity = nil
    playbackNotice = nil
    playbackQueue.clear()
    eofObservation = nil
    clipGeneration = UUID()
  }
  private func observeQueueIdentity() {
    queueIdentityTask = Task { [weak self, service] in
      for await event in await service.identityEvents() {
        guard let self, !Task.isCancelled else { return }
        // Events are coalesced (newest kept), so every decision below uses this one snapshot of
        // the current identity rather than mixing it with the event's possibly older values.
        let displaySnapshot = await service.authSnapshot()
        progressReporter.identityChanged(to: displaySnapshot)
        watchHistory.refreshOfficial(force: true)
        if let record = pausedBrowsing.suspension,
          record.binding.epoch != displaySnapshot.epoch
            || record.binding.revision != displaySnapshot.identityRevision
        {
          pausedBrowsing.invalidate()
          player.suspendForBrowsing()
        }
        downloadQueue.cancel(notMatching: displaySnapshot)
        let identity = (epoch: displaySnapshot.epoch, revision: displaySnapshot.identityRevision)
        if let previous = accountDisplayIdentity,
          previous.epoch != identity.epoch || previous.revision != identity.revision
        {
          if selected != nil { cdn.detach() }
          cancelNextPlayback()
          account = "登录"
          accountMID = nil
          accountAvatar = nil
          accountLevel = nil
          accountMembership = displaySnapshot.state == .needsLogin ? .inactive : .unknown
          unreadMessageCount = 0
          DanmakuShieldSync.shared.configure(service: service, mid: nil)
          // Opening the login sheet bumps the identity without changing the account; show it again.
          // Opening the login sheet bumps the identity without changing the account; show it again.
          if displaySnapshot.state != .needsLogin {
            Task { [weak self] in await self?.loginCompleted(dismissLogin: false) }
          }
          refreshStreamsForIdentity()
        }
        accountDisplayIdentity = identity
        reportIdentity = displaySnapshot
        configureNotifications()
        if playbackQueue.invalidate(
          epoch: displaySnapshot.epoch, revision: displaySnapshot.identityRevision)
        {
          pausedBrowsing.invalidate()
          if queueLoadIdentity != nil {
            // Leave the page instead of a dead player that can no longer load anything.
            closePlayer()
            error = "登录状态已变化，播放列表已停止，请重新打开。"
          }
          queueLoadIdentity = nil
          playbackNotice = nil
          eofObservation = nil
          clipGeneration = UUID()
        }
        if let pending = curatedIdentity,
          pending.epoch != displaySnapshot.epoch
            || pending.revision != displaySnapshot.identityRevision
        {
          cancelCuratedPlaylist()
        }
        #if DEBUG
          if let debugAfterIdentityEvent { await debugAfterIdentityEvent(event) }
        #endif
      }
    }
  }
  private func checkCurrentLoad(_ generation: UUID, expected: AuthSnapshot?) async throws {
    try Task.checkCancellation()
    guard generation == clipGeneration else { throw CancellationError() }
    if let expected {
      let current = await service.authSnapshot()
      try Task.checkCancellation()
      guard generation == clipGeneration,
        current.epoch == expected.epoch, current.identityRevision == expected.identityRevision
      else {
        throw CancellationError()
      }
    }
  }
  private func observePlaybackEnd() {
    eofObservation = nil
    guard selected != nil else { return }
    let generation = clipGeneration
    endPrompted = false
    eofObservation = player.clock.$time.combineLatest(player.$duration, player.$eofReached).sink {
      [weak self] position, duration, ended in
      guard let self, self.clipGeneration == generation,
        self.selected != nil, self.canPlayNext
      else { return }
      let atEnd =
        ended
        || (duration > 5
          && abs(position - duration) < (self.appSettings.bool(.skipNextPrompt) ? 0.1 : 2))
      if !atEnd {
        self.endPrompted = false
        return
      }
      guard !self.endPrompted else { return }
      self.player.endTemporarySpeed()
      self.requestNextPlayback()
    }
  }
  private func requestNextPlayback() {
    // 依次播放 pauses at the end of its last clip instead of moving on.
    guard canPlayNext, !clipPlayback.isActive, pausedBrowsing.allowsAutomaticAdvance, !endPrompted
    else { return }
    endPrompted = true
    cancelNextPlayback()
    // 分P连播有自己的开关；番剧、列表、合集、相关仍由「播完后自动播放下一个」控制。
    // 关掉分P连播时停在当前P结尾，不跳过剩余P直接进列表。
    let allowed: Bool
    if pgcPlayback != nil {
      allowed = appSettings.bool(.autoNext)
    } else {
      allowed = PlaybackNavigation.shouldAutoAdvance(
        videoNavigation(),
        autoNext: appSettings.bool(.autoNext), autoNextPart: appSettings.bool(.autoNextPart))
    }
    guard allowed else { return }
    if appSettings.bool(.skipNextPrompt) {
      playNext()
      return
    }
    nextPlaybackDeadline = Date().addingTimeInterval(8)
    nextPlaybackTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(8)) } catch { return }
      guard let self, !Task.isCancelled, self.nextPlaybackDeadline != nil else { return }
      self.playNext()
    }
  }
  func cancelNextPlayback() {
    nextPlaybackTask?.cancel()
    nextPlaybackTask = nil
    if nextPlaybackDeadline != nil { nextPlaybackDeadline = nil }
  }
  private func playbackDidLoad(identity: AuthSnapshot? = nil) {
    if PerformanceOptions.anonymousRequested { return }
    let identity = identity ?? reportIdentity
    let target = pgcPlayback?.player ?? player
    guard !target.terminalFailure else { return }
    if let episode = pgcPlayback?.episode, let aid = episode.aid, let cid = episode.cid {
      progressReporter.begin(
        .init(aid: aid, cid: cid, episode: episode.id, season: episode.seasonID), player: target,
        identity: identity)
    } else if pgcPlayback == nil, let video = selected, let aid = video.aid, let cid = video.cid {
      progressReporter.begin(
        .init(
          aid: aid, cid: cid, bvid: video.bvid, title: video.title,
          author: video.author, authorID: video.authorID ?? 0,
          cover: video.cover?.absoluteString ?? "", duration: video.duration), player: target,
        identity: identity)
    }
    let title = pgcPlayback?.episode?.title ?? selected?.title ?? ""
    let author = pgcPlayback?.details?.season.title ?? selected?.author ?? ""
    if !usesUIFixtures {
      if let episode = pgcPlayback?.episode,
        let web = URL(string: "https://www.bilibili.com/bangumi/play/ep\(episode.id)")
      {
        watchActivity.begin(
          .init(
            link: "\(AppIdentity.urlScheme)://episode/\(episode.id)", web: web, title: title,
            author: author))
      } else if pgcPlayback == nil, let video = selected {
        let id = video.bvid.hasPrefix("BV") ? video.bvid : video.aid.map { "av\($0)" } ?? ""
        if !id.isEmpty, let web = URL(string: "https://www.bilibili.com/video/\(id)") {
          watchActivity.begin(
            .init(
              link: "\(AppIdentity.urlScheme)://video/\(id)", web: web, title: title, author: author
            ))
        }
      }
      var previous: (@MainActor @Sendable () -> Void)?
      var next: (@MainActor @Sendable () -> Void)?
      if canPlayPrevious { previous = { [weak self] in self?.playPrevious() } }
      if canPlayNext { next = { [weak self] in self?.playNext() } }
      systemMedia.attach(
        player: target, title: title, artist: author,
        previous: previous, next: next)
      artworkTask?.cancel()
      if let cover = pgcPlayback?.episode?.cover ?? selected?.cover {
        artworkTask = Task { @MainActor [weak self, weak target] in
          guard let image = try? await ImageCache.shared.imageForReader(for: cover),
            !Task.isCancelled,
            let self, let target, (self.pgcPlayback?.player ?? self.player) === target
          else { return }
          self.systemMedia.updateArtwork(NSImage(cgImage: image, size: .zero))
        }
      }
    }
    // A new engine starts without shaders: put the checked 画面增强 modes back on it.
    applyShaders(reportingDropped: false)
    // The open's own choice (or the default) applies once; later loads keep the picture where it is.
    if let mode = pendingOpenMode {
      pendingOpenMode = nil
      applyOpenMode(mode)
    } else if playbackDetached {
      refreshPlaybackWindowContent()
    }
    updateMiniPlayerAspect()
  }
  /// Where an open shows its picture and, in the standalone window, how that window looks.
  /// An explicit choice (a card's 在独立窗口播放, the window toggle) is a plain window; only
  /// 设置 › 打开视频时 set to 独立窗口 carries its saved 全屏 / 小窗 look into it.
  private struct OpenPlacement {
    let mode: MacOpenMode
    /// `displayMode` value for the standalone window (default, fullscreen or compact); nil
    /// keeps an already shown window as it is (a fresh one is plain).
    var windowDisplay: String? = "default"
  }
  /// 设置 › 打开视频时, resolved for this open.
  private var defaultOpenPlacement: OpenPlacement {
    let mode = MacOpenMode(appSettings)
    return OpenPlacement(
      mode: mode, windowDisplay: mode == .detached ? appSettings.text(.displayMode) : "default")
  }
  /// Where the next load of a newly opened video or episode shows its picture; nil after it
  /// was applied (automatic loads such as the next part keep the current place).
  private var pendingOpenMode: OpenPlacement?
  /// The user moved the picture (standalone window, mini window, back to the main window, full
  /// screen) while an open was still loading: their choice stands, so that load leaves the
  /// windows as they are instead of applying the open's earlier placement.
  func userPlacedPicture() { pendingOpenMode = nil }
  private func applyOpenMode(_ placement: OpenPlacement) {
    switch placement.mode {
    case .detached:
      if playbackDetached {
        refreshPlaybackWindowContent(displayMode: placement.windowDisplay)
      } else {
        presentPlaybackWindow(displayMode: placement.windowDisplay ?? "default")
      }
    case .compact:
      if !compactPlayer { presentMiniPlayer() }
    case .fullScreen:
      // The mini window never goes full screen; the standalone window does.
      if compactPlayer { return }
      if let window = player.surface?.window ?? NSApp.mainWindow,
        !window.styleMask.contains(.fullScreen)
      {
        window.toggleFullScreen(nil)
      }
    case .mainWindow:
      if playbackDetached { refreshPlaybackWindowContent() }
    }
  }
  func togglePlaybackWindow() {
    guard hasPlayback else { return }
    userPlacedPicture()
    if playbackDetached {
      closeDetachedPlayback()
    } else {
      presentPlaybackWindow()
    }
  }
  /// Closing the standalone window ends playback instead of putting the picture back on the
  /// main window. `closePlayer` clears any playback route, so the main window keeps its list.
  func closeDetachedPlayback() {
    userPlacedPicture()
    detachedPanelShown = false
    closePlayer()
  }
  /// Moves the picture into the standalone window, shown as `displayMode` (a plain window
  /// unless 设置 › 打开视频时 asked for 全屏 / 小窗 there).
  private func presentPlaybackWindow(displayMode: String = "default") {
    guard hasPlayback else { return }
    finishBrowsingForPlacement()
    closeMiniPlayer(activateMain: false)
    playbackDetached = true
    detachedPanelShown = false
    browsingBesidePlayback = true
    overlays.removeAll(where: Self.isPlayerRoute)
    // Remove the primary SwiftUI surface before creating its single new owner.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.playbackDetached, self.hasPlayback else { return }
      #if DEBUG
        if self.debugSuppressPlaybackWindows { return }
      #endif
      self.refreshPlaybackWindowContent(displayMode: displayMode)
    }
  }
  /// Puts the playing page into the standalone window. With `displayMode` (an open) the window
  /// takes that look; without it (next part, playlist, reload) it stays as it is.
  private func refreshPlaybackWindowContent(displayMode: String? = nil) {
    #if DEBUG
      if debugSuppressPlaybackWindows { return }
    #endif
    let host = NSHostingView(rootView: DetachedPlaybackContent(model: self).themeRevision())
    playbackWindow.onUserPlaced = { [weak self] in self?.userPlacedPicture() }
    playbackWindow.onFullScreen = { [weak self] in self?.setWindowFullScreen($0, detached: true) }
    playbackWindow.present(
      content: host, mainWindow: (NSApp.delegate as? AppDelegate)?.window,
      displayMode: displayMode
    ) { [weak self] in
      // The red close button (and any other close path) ends playback. The main window stays
      // on its list instead of being pulled back to the playback page.
      self?.closeDetachedPlayback()
    }
  }
  /// 小窗 on or off (⇧⌘P). Opening it leaves full screen and the standalone window first; the
  /// main window keeps its size and shows a placeholder. Closing returns the picture to the
  /// main window and brings that window forward.
  func toggleCompactPlayer() {
    guard hasPlayback else { return }
    userPlacedPicture()
    if compactPlayer { closeMiniPlayer(activateMain: true) } else { presentMiniPlayer() }
  }
  private var mainWindow: NSWindow? { (NSApp.delegate as? AppDelegate)?.window }
  /// Windows that show only app content: the main window, the mini panel and the detached
  /// player. Their keys belong to the app, so keys that act nowhere there must not beep.
  var contentWindows: [NSWindow] {
    [mainWindow, playbackWindow.window, miniPlayer.panel,
      player.surface?.window, pgcPlayback?.player.surface?.window,
      livePlayback?.player.surface?.window].compactMap { $0 }
  }
  private func presentMiniPlayer() {
    guard hasPlayback, !compactPlayer else { return }
    finishBrowsingForPlacement()
    if playbackDetached {
      playbackWindow.close(showMain: false, notify: false)
      playbackDetached = false
    }
    if let window = mainWindow, window.styleMask.contains(.fullScreen) {
      window.toggleFullScreen(nil)
    }
    compactPlayer = true
    // The root swaps the page for its placeholder first, removing the current surface; the
    // panel then becomes the one owner of the picture.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.compactPlayer, self.hasPlayback else { return }
      #if DEBUG
        if self.debugSuppressPlaybackWindows { return }
      #endif
      let host = NSHostingView(rootView: MiniPlayerContent(model: self, coordinator: self.miniPlayer).themeRevision())
      self.miniPlayer.present(content: host, aspect: self.playbackAspect) { [weak self] key in
        self?.miniPlayerKey(key)
      }
    }
  }
  /// 小/中/大 preset in the mini window: the content calls this directly instead of looking the
  /// hosting window up, so the buttons keep working whatever SwiftUI's update order.
  func resizeMiniPlayer(width: CGFloat) {
    guard compactPlayer else { return }
    miniPlayer.resize(toWidth: width)
  }
  /// Closes the mini window. Its surface goes first, so the page that takes the picture back
  /// creates the only one.
  func closeMiniPlayer(activateMain: Bool) {
    guard compactPlayer else { return }
    miniPlayer.close()
    compactPlayer = false
    restorePlaybackPage()
    if activateMain, let window = mainWindow {
      NSApp.activate()
      PlaybackKeyboardInput.resignStaleTextFocus(in: window)
      window.makeKeyAndOrderFront(nil)
    }
  }
  /// Width ÷ height of the playing stream; live rooms and unknown sizes use 16:9.
  private var playbackAspect: CGFloat {
    guard livePlayback == nil, let stream = pgcPlayback?.selectedStream ?? selectedStream else {
      return CGFloat(MiniWindowSizing.fallbackAspect)
    }
    return CGFloat(MiniWindowSizing.aspect(width: stream.width, height: stream.height))
  }
  /// The mini window follows the video's size once it is known, and the next item's when
  /// playback moves on.
  private func updateMiniPlayerAspect() {
    guard compactPlayer else { return }
    miniPlayer.update(aspect: playbackAspect)
  }
  /// Space and ←/→ in the mini window while the menu bar is not handling them.
  private func miniPlayerKey(_ key: MiniPlayerCoordinator.Key) {
    switch key {
    case .togglePause: player.togglePause()
    case .back: miniPlayerStep(up: false)
    case .forward: miniPlayerStep(up: true)
    }
  }

  private func miniPlayerStep(up: Bool) {
    guard livePlayback == nil else { return }
    if PlayerArrowAction(settings: appSettings) == .speed {
      player.setSpeed(PlayerArrowAction.adjustedSpeed(current: player.speed, up: up))
      return
    }
    let step = appSettings.number(up ? .stepForward : .stepBackward)
    if up {
      player.seek(min(player.duration, player.time + step))
    } else {
      player.seek(max(0, player.time - step))
    }
  }
  /// The main window is in full screen, or entering it (set before the transition moves the
  /// frame, so the layout switches first). Leaving keeps it until the frame is back at its
  /// windowed size (`PlayerFullScreenTransition`).
  @Published private(set) var mainWindowFullScreen = false
  /// The same for the standalone playback window.
  @Published private(set) var playbackWindowFullScreen = false
  /// The main window's playback page fills the screen: picture, danmaku and controls only,
  /// without the sidebar, the toolbar and the right column.
  var immersiveMainPlayback: Bool { mainWindowFullScreen && showsPlayerInMainWindow }
  /// The main window shows the playing page itself (not the placeholder of the mini window or
  /// the standalone window).
  var showsPlayerInMainWindow: Bool { mainShowsPlayer && !playbackElsewhere }
  /// Called by the windows' full-screen transitions. The layout changes without animation: the
  /// transition itself moves the window.
  func setWindowFullScreen(_ value: Bool, detached: Bool) {
    guard (detached ? playbackWindowFullScreen : mainWindowFullScreen) != value else { return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      if detached {
        playbackWindowFullScreen = value
      } else {
        _ = pausedBrowsing.presentationChanged(.nativeFullScreen, binding: browsingBinding)
        mainWindowFullScreen = value
      }
    }
  }
  /// Full screen for the window showing the picture. From the mini window the picture first
  /// returns to the main window, which then enters full screen.
  func togglePlayerFullScreen() {
    guard hasPlayback else { return }
    userPlacedPicture()
    if pausedBrowsing.isBrowsing {
      let resume =
        pausedBrowsing.presentationChanged(.playbackFullScreen, binding: browsingBinding) ?? false
      browsingBesidePlayback = false
      if let index = overlays.lastIndex(where: Self.isPlayerRoute) {
        overlays = Array(overlays.prefix(index + 1))
      }
      player.finishBrowsing(resume: resume)
      retryDeferredVideo(resume: resume)
    }
    if compactPlayer {
      closeMiniPlayer(activateMain: true)
      // Let SwiftUI put the page back before the native transition.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.hasPlayback, !self.compactPlayer, let window = self.mainWindow,
          !window.styleMask.contains(.fullScreen)
        else { return }
        window.toggleFullScreen(nil)
      }
      return
    }
    guard let window = player.surface?.window ?? NSApp.mainWindow else { return }
    window.toggleFullScreen(nil)
  }
  /// 把播放流所用编码写回设置项，使下次打开视频/剧集仍能选中同一种编码。
  /// 单视频与剧集两条切换路径都走这里，避免只改内存而不落盘。
  func persistCodec(for stream: MediaStream) {
    let codec: PlaybackCodec =
      stream.codec.hasPrefix("av01")
      ? .av1 : (stream.codec.hasPrefix("hev") || stream.codec.hasPrefix("hvc") ? .hevc : .h264)
    // The codec is a catalog setting: change it through the settings model, so the settings
    // window, `appSettings` and the stored value agree (and a later edit cannot revert it).
    settingsModel.set(.codec, .text(codec.rawValue))
  }
  /// `persist: false` is used by automatic downgrades so they do not overwrite the user's choice.
  func changeQuality(_ stream: MediaStream, persist: Bool = true, recovering: Bool = false) {
    guard let manifest, manifest.video.contains(where: { $0.id == stream.id }),
      let audio = selectedAudio.flatMap({ selected in manifest.audio.first { $0.id == selected.id }
      })
        ?? manifest.audio.max(by: { $0.quality < $1.quality })
    else { return }
    selectedStream = stream
    selectedAudio = audio
    if persist {
      playbackPreferences.lastQuality = stream.quality
      persistCodec(for: stream)
    }
    if usesUIFixtures {
      #if DEBUG
        guard debugAllowFixtureQualityChanges else { return }
      #else
        return
      #endif
    }
    if persist {
      FeedbackCenter.warnSoftwareDecodeIfNeeded(stream, supportsHardware: Self.supportsHardware)
    }
    let target = player
    let generation = clipGeneration
    let request = Task { [weak self] in
      guard let self else { return }
      let result = await self.cdn.prepare(
        video: stream, audio: audio,
        avoidP2P: self.playbackPreferences.avoidP2P, allowProbe: false,
        preserveRecovery: recovering,
        reportFailureTo: target)
      guard self.player === target, self.clipGeneration == generation,
        self.selectedStream?.id == stream.id
      else { return }
      #if DEBUG
        if let debugAfterQualityPrepare { await debugAfterQualityPrepare() }
      #endif
      guard self.player === target, self.clipGeneration == generation,
        self.selectedStream?.id == stream.id
      else { return }
      switch result {
      case .prepared(let prepared):
        target.load(
          video: prepared.video, audio: prepared.audio, start: target.time, paused: target.paused)
        await self.attachCDN(to: target, ticket: prepared.ticket)
      case .superseded, .failed:
        return
      }
    }
    #if DEBUG
      debugQualityRequest = request
    #endif
  }
  func changeAudio(_ stream: MediaStream) {
    guard let manifest, let video = selectedStream,
      manifest.audio.contains(where: { $0.id == stream.id })
    else { return }
    selectedAudio = stream
    playbackPreferences.audioStreamID = stream.id
    guard !usesUIFixtures else { return }
    let target = player
    let generation = clipGeneration
    let request = Task { [weak self] in
      guard let self else { return }
      let result = await self.cdn.prepare(
        video: video, audio: stream,
        avoidP2P: self.playbackPreferences.avoidP2P, allowProbe: false, reportFailureTo: target)
      guard self.player === target, self.clipGeneration == generation,
        self.selectedAudio?.id == stream.id, self.selectedStream?.id == video.id
      else { return }
      switch result {
      case .prepared(let prepared):
        target.load(
          video: prepared.video, audio: prepared.audio, start: target.time, paused: target.paused)
        await self.attachCDN(to: target, ticket: prepared.ticket)
      case .superseded, .failed:
        return
      }
    }
    #if DEBUG
      debugQualityRequest = request
    #endif
  }
  /// One step down, keeping the codec family when possible.
  private func downgradeQuality() -> Bool {
    guard let manifest, let current = selectedStream else { return false }
    let lower = manifest.video.filter { $0.quality < current.quality }.sorted {
      $0.quality > $1.quality
    }
    let family = current.codec.prefix(3)
    guard let next = lower.first(where: { $0.codec.hasPrefix(family) }) ?? lower.first else {
      return false
    }
    changeQuality(next, persist: false, recovering: true)
    return true
  }
  /// Gives the CDN layer the hooks it needs to rebuild URLs or step quality down.
  func attachCDN(to target: PlayerModel, ticket: Int) async {
    let generation = clipGeneration
    let video = selected
    let stream = selectedStream
    let audioStream = selectedAudio
    let identity = await service.authSnapshot()
    guard player === target, clipGeneration == generation else { return }
    let refresh: (() async throws -> (MediaStream, MediaStream?))? =
      usesUIFixtures
      ? nil
      : { [weak self, weak target] in
        guard let self, let target, self.player === target, let video else {
          throw CancellationError()
        }
        try await self.checkCurrentLoad(generation, expected: identity)
        let streams = try await self.service.playback(video, expectedIdentity: identity)
        try await self.checkCurrentLoad(generation, expected: identity)
        guard self.player === target else { throw CancellationError() }
        let choice = try PlaybackSelector.select(
          streams, preferences: self.playbackPreferences,
          supportsHardware: Self.supportsHardware)
        let selected =
          streams.video.first { $0.quality == stream?.quality && $0.codec == stream?.codec }
          ?? choice.video
        let audio =
          streams.audio.first { $0.id == audioStream?.id }
          ?? streams.audio.first { $0.id == self.selectedAudio?.id } ?? choice.audio
        self.manifest = streams
        self.selectedStream = selected
        self.selectedAudio = audio
        self.playbackPreferences.audioStreamID = audio.id
        return (selected, audio)
      }
    cdn.attach(
      player: target, ticket: ticket,
      reload: { [weak target] video, audio in
        guard let target else { return }
        target.load(video: video, audio: audio, start: target.time, paused: target.paused)
      }, downgrade: { [weak self] in self?.downgradeQuality() ?? false }, refresh: refresh)
  }
  /// Applies the checked 画面增强 modes to the playing engine, so the menu's checkmarks always
  /// match what is drawn. A choice this engine cannot run (or that no longer exists) is
  /// unchecked instead of staying checked without effect.
  func applyShaders(reportingDropped: Bool = true) {
    let runnable = shaderSelections.filter { family, name in
      ShaderCatalog.presets.contains { $0.family == family && $0.name == name && !$0.unavailable }
    }
    if runnable != shaderSelections {
      shaderSelections = runnable
      if reportingDropped { error = "此画面增强模式需要带有坐标去重修复的 libmpv。" }
    }
    // A fresh engine has no shaders; nothing to send when none are chosen.
    guard !runnable.isEmpty || reportingDropped else { return }
    let target = pgcPlayback?.player ?? player
    // Shaders run on the high-quality scalers they always had, also when power saving chose fast.
    if !runnable.isEmpty { target.prepareForShaders() }
    target.set("glsl-shaders", ShaderCatalog.paths(runnable).joined(separator: ":"))
  }
  func enqueueDownload() {
    if selected != nil || pgcPlayback?.episode != nil { showingDownloadOptions = true }
  }
  func copyDownloadCommand(options: DownloadOptions) {
    let source =
      options.episodeID.map { "ep\($0)" }
      ?? selected.map { $0.bvid.isEmpty ? "av\($0.aid ?? 0)" : $0.bvid }
    guard let source else {
      error = "当前播放内容没有可用的下载标识。"
      return
    }
    actionNotice = nil
    error = nil
    do {
      let settings = MacSettings.load(from: PerformanceEnvironment.defaults)
      let executable = settings.text(.bbdownPath).isEmpty ? "BBDown" : settings.text(.bbdownPath)
      let formats = pgcPlayback?.manifest?.formats ?? manifest?.formats ?? []
      let description = formats.first { $0.quality == options.quality }?.description
      if options.content == .video, description == nil {
        throw BiliError.invalidResponse("没有所选画质的格式描述，请刷新播放信息。")
      }
      let command = try BBDownCommand.build(
        source: source, options: options, executable: executable, ffmpeg: Self.ffmpeg.path,
        qualityDescription: description)
      NSPasteboard.general.clearContents()
      guard NSPasteboard.general.setString(command, forType: .string) else {
        throw BiliError.dependency("没能把下载命令写入剪贴板，请重试。")
      }
      actionNotice = "下载命令已复制。命令使用网页地址且不含登录信息，请自行在终端运行。"
    } catch { self.error = error.localizedDescription }
  }
  func startDownload(options: DownloadOptions) {
    guard !usesUIFixtures else {
      error = "本地样本不下载媒体；可以拷贝不含登录信息的命令。"
      return
    }
    var choices: [(String, String, DownloadOptions)] = []
    let namingTemplate = MacSettings.load(from: PerformanceEnvironment.defaults).text(.downloadNamingTemplate)
    if let playback = pgcPlayback, let current = playback.episode {
      let all = playback.details?.episodes ?? [current]
      let indices =
        options.allPages
        ? Array(all.indices)
        : options.pages.isEmpty
          ? all.indices.filter { all[$0].id == current.id } : options.pages.map { $0 - 1 }
      for index in indices where all.indices.contains(index) {
        var choice = options
        choice.episodeID = all[index].id
        choice.cid = all[index].cid
        choice.pages = [index + 1]
        choice.allPages = false
        let episode = all[index]
        choice.stem = DownloadNaming.stem(template: namingTemplate, context: DownloadNamingContext(
          up: playback.details?.season.title ?? "", title: episode.title,
          bvid: episode.bvid.isEmpty ? "ep\(episode.id)" : episode.bvid,
          cid: episode.cid, page: index + 1, publishedAt: playback.details?.season.publishedAt))
        choices.append(("ep\(episode.id)", episode.title, choice))
      }
    } else if let video = selected {
      let parts = videoDetails?.parts ?? []
      let chosen =
        options.allPages
        ? parts
        : options.pages.isEmpty
          ? parts.filter { $0.cid == video.cid } : parts.filter { options.pages.contains($0.page) }
      let source = video.bvid.isEmpty ? "av\(video.aid ?? 0)" : video.bvid
      if chosen.isEmpty && options.pages.isEmpty && !options.allPages {
        var choice = options
        choice.cid = video.cid
        choice.stem = DownloadNaming.stem(template: namingTemplate, context: DownloadNamingContext(
          up: video.author, title: video.title, bvid: source,
          cid: video.cid, publishedAt: video.publishedAt))
        choices.append((source, video.title, choice))
      } else {
        for part in chosen {
          var choice = options
          choice.cid = part.cid
          choice.pages = [part.page]
          choice.allPages = false
          choice.stem = DownloadNaming.stem(template: namingTemplate, context: DownloadNamingContext(
            up: video.author, title: "\(video.title) · \(part.title)", bvid: source,
            cid: part.cid, page: part.page, publishedAt: video.publishedAt))
          choices.append((source, "\(video.title) · \(part.title)", choice))
        }
      }
    }
    guard downloadQueue.canSave, !choices.isEmpty else {
      error = "没有可下载的分集。"
      return
    }
    let launch: (URL) -> Void = { [weak self] directory in
      guard let self else { return }
      self.downloadQueue.launch(
        choices.map { (source: $0.0, title: $0.1, options: $0.2) }, directory: directory)
      self.showingDownloadOptions = false
    }
    if !options.directory.isEmpty {
      launch(URL(fileURLWithPath: options.directory))
    } else {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.prompt = "保存到此文件夹"
      panel.begin { response in
        MainActor.assumeIsolated {
          if response == .OK, let directory = panel.url { launch(directory) }
        }
      }
    }
  }
  func retryDownload(_ record: DownloadRecord) { downloadQueue.retry(record) }
  func cancelDownload(_ id: String) { downloadQueue.cancel(id) }
  func loginCompleted(token: UInt64? = nil, dismissLogin: Bool = true) async {
    let generation = authCallbacks.generation
    let initial = await service.authSnapshot()
    guard authCallbacks.accepts(generation), token == nil || token == initial.epoch,
      initial.state != .needsLogin
    else { return }
    accountDisplayIdentity = (epoch: initial.epoch, revision: initial.identityRevision)
    let tokenMID = initial.token?.mid
    let cookieMID =
      tokenMID == nil ? await service.cookieValue("DedeUserID").flatMap(Int64.init) : nil
    let initialWebMID = tokenMID ?? cookieMID
    account = "已登录"
    accountMID = initialWebMID
    accountAvatar = nil
    accountLevel = nil
    accountMembership = .unknown
    memberOnlyPrompt = nil
    do {
      let mid = initial.token?.mid
      let profile: LibraryUser?
      let name: String
      let membership: AccountMembership
      if let mid {
        let fetched = try await service.libraryProfile(mid: mid)
        profile = fetched
        name = fetched.name
        membership = fetched.isVIP ? .active : .inactive
      } else {
        profile = nil
        let nav = try await service.accountNav()
        name = nav.name
        membership = nav.membership
      }
      // Web-only sign-in has no app token mid; the shield list still belongs to the Web
      // account. Read it before the final identity check so nothing awaits after it.
      let webMid = mid == nil ? initialWebMID : nil
      let current = await service.authSnapshot()
      guard authCallbacks.accepts(generation), current.epoch == initial.epoch,
        current.identityRevision == initial.identityRevision,
        current.state != .needsLogin, !Task.isCancelled
      else { return }
      account = current.state == .appAuthorized ? name : "\(name)（仅网页登录）"
      accountMID = mid ?? webMid
      if mid == nil, let webMid, webMid > 0 {
        DanmakuShieldSync.shared.configure(service: service, mid: webMid)
      }
      accountAvatar = profile?.avatar
      accountLevel = profile?.level
      accountMembership = membership
      if dismissLogin { showingLogin = false }
      configureNotifications()
    } catch is CancellationError {} catch {
      if authCallbacks.accepts(generation) { self.error = "无法获取登录账号，请重试" }
    }
  }
  func logout() {
    downloadQueue.cancelAll()
    authCallbacks.invalidate()
    accountTask?.cancel()
    showingLogin = false
    account = "登录"
    accountAvatar = nil
    accountLevel = nil
    accountMembership = .inactive
    memberOnlyPrompt = nil
    accountMID = nil
    DanmakuShieldSync.shared.configure(service: service, mid: nil)
    notifications.stop()
    watchActivity.clearSpotlight()
    unreadMessageCount = 0
    accountTask = Task {
      do { try await service.logout() } catch {
        self.error = "登录已在内存中清除；本机保存的登录信息未能删除，请检查「应用程序支持」目录权限"
      }
    }
  }
  func shutdown() {
    rememberHistoryPosition()
    browsingBesidePlayback = false
    clipPlayback.stop(.stopped)
    // Last reliable moment to publish settings and shield rules; it gives up after a second so
    // quitting never hangs on a folder that went away.
    SyncController.shared.flushAndStop()
    aiRuntime?.shutdown()
    progressReporter.flush()
    cancelNextPlayback()
    notifications.stop()
    scrollAcceleration.stop()
    playbackFeatures.shutdown()
    artworkTask?.cancel()
    systemMedia.clear()
    watchActivity.end()
    playbackWindow.close(showMain: false, notify: false)
    miniPlayer.close()
    pgcPlayback?.shutdown()
    pgcPlayback = nil
    livePlayback?.shutdown()
    livePlayback = nil
    liveMediaSubscription = nil
    cancelCuratedPlaylist()
    clearPlaybackQueue()
    queueIdentityTask?.cancel()
    queueIdentityTask = nil
    authCallbacks.invalidate()
    accountTask?.cancel()
    loadTask?.cancel()
    downloadQueue.cancelAll()
    cdn.detach()
    player.shutdown()
    MpvEnginePool.shared.drain()
  }
}
