import CoreFoundation
import Foundation

private struct AnyCodingKey: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

// Enum-backed containers can omit unknown JSON keys, so inspect them with an open key type.
private func exactCodingKeys(in decoder: any Decoder) throws -> Set<String> {
  try decoder.container(keyedBy: AnyCodingKey.self).allKeys.reduce(into: []) { $0.insert($1.stringValue) }
}

/// The categories of the settings window, in sidebar order.
public enum MacSettingGroup: String, CaseIterable, Sendable {
  case general = "通用", interface = "用户界面", playback = "播放", danmaku = "弹幕", live = "直播", network = "网络"
  case controls = "控制", download = "下载与截图", notifications = "通知", privacy = "隐私", ai = "AI", advanced = "高级"
}

public enum PlayerControlBarPosition: String, CaseIterable, Sendable {
  case floating, top, bottom
  public var title: String {
    switch self {
    case .floating: "浮动"
    case .top: "顶部"
    case .bottom: "底部"
    }
  }
  public init(settings: MacSettings) {
    self = Self(rawValue: settings.text(.playerControlBarPosition)) ?? .floating
  }
}

public enum PlayerArrowAction: String, CaseIterable, Sendable {
  case seek, speed
  public var title: String {
    switch self {
    case .seek: "快退 / 快进"
    case .speed: "减速 / 加速"
    }
  }
  public init(settings: MacSettings) {
    self = Self(rawValue: settings.text(.playerArrowAction)) ?? .seek
  }
  public static let speedChoices = Array(stride(from: 0.25, through: 4, by: 0.25))
  public static func adjustedSpeed(current: Double, up: Bool) -> Double {
    up ? Self.speedChoices.first { $0 > current + 0.01 } ?? 4
      : Self.speedChoices.last { $0 < current - 0.01 } ?? 0.25
  }
}
/// The accent stored in preferences as six hex digits, without a leading `#`.
public enum AppAccentColor {
  public static let defaultHex = "2EC0F7"
  public static func normalize(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard trimmed.count == 6, trimmed.allSatisfy(\.isHexDigit) else { return nil }
    return trimmed.uppercased()
  }
}

/// Retired keys (Windows-only renderer switches and the old top navigation toggle) are no
/// longer cases here and are never read; values already saved under their UserDefaults keys
/// stay where they are. See `MacSettingsCatalog.retiredKeys`.
public enum MacSettingKey: String, CaseIterable, Sendable {
  case theme = "appTheme", accentColor = "Manping.accentColor"
  case codec = "preferredCodec", quality = "preferredVideoQuality", avoidP2P = "playWithoutP2P"
  case audioQuality = "Manping.audioQuality"
  case stepForward = "Manping.stepForward", stepBackward = "Manping.stepBackward", temporarySpeed = "Manping.temporarySpeed"
  case globalSpeed = "Manping.globalSpeed", bottomProgress = "Manping.bottomProgress", speed = "Manping.playbackSpeed"
  case reportProgress = "Manping.reportProgress", spotlightIndex = "Manping.spotlightIndex", autoSkipClips = "Manping.autoSkipClips"
  case historySync = "Manping.historySync", historyServer = "Manping.historyServer"
  case liveText = "Manping.liveText"
  case liveAllowPaidGifts = "Manping.liveAllowPaidGifts", livePaidConfirmThreshold = "Manping.livePaidConfirmThreshold"
  case liveHideGifting = "Manping.liveHideGifting", livePureMode = "Manping.livePureMode"
  case liveGiftEffects = "Manping.liveGiftEffects", liveGuardEffects = "Manping.liveGuardEffects"
  case liveSuperChatEffects = "Manping.liveSuperChatEffects", liveLotteryBanner = "Manping.liveLotteryBanner"
  case liveInteractNotices = "Manping.liveInteractNotices"
  case volume = "Manping.defaultVolume", danmakuEnabled = "Manping.danmakuEnabled", danmakuFontSize = "Manping.danmakuFontSize"
  case liveDanmakuAggregation = "Manping.liveDanmakuAggregation"
  case liveDanmakuAggregationWindow = "Manping.liveDanmakuAggregationWindow"
  case liveDanmakuAggregationSimilarity = "Manping.liveDanmakuAggregationSimilarity"
  case danmakuOpacity = "Manping.danmakuOpacity", danmakuSpeed = "Manping.danmakuSpeed", screenshotFormat = "Manping.screenshotFormat"
  case danmakuFrameRate = "Manping.danmakuFrameRate", danmakuGlyphStyle = "Manping.danmakuGlyphStyle"
  case videoSmoothMotion = "Manping.videoSmoothMotion", fullscreenSurround = "Manping.fullscreenSurround"
  case integratedPlayer = "Manping.integratedPlayer", decode = "Manping.decode"
  case displayMode = "Manping.displayMode", skipNextPrompt = "Manping.skipNextPrompt", autoNextRelated = "Manping.autoNextRelated"
  case autoNext = "Manping.autoNext", autoNextPart = "Manping.autoNextPart"
  case endWithPlaylist = "Manping.endWithPlaylist", liveWebPlayer = "Manping.liveWebPlayer"
  case autoLoadHistory = "autoLoadHistory"
  case customMpv = "Manping.customMpv", customLibMpv = "Manping.customLibMpv"
  case audioExclusive = "Manping.audioExclusive", audioChannels = "Manping.audioChannels", mpvProfile = "Manping.mpvProfile"
  case volumeNormalization = "Manping.volumeNormalization"
  case preciseSeek = "Manping.preciseSeek", cacheMB = "Manping.cacheMB", backCacheMB = "Manping.backCacheMB"
  case cacheSeconds = "Manping.cacheSeconds", diskCache = "Manping.diskCache", diskCacheDirectory = "Manping.diskCacheDirectory"
  case maxVolume = "Manping.maxVolume", screenshotDirectory = "Manping.screenshotDirectory", screenshotAction = "Manping.screenshotAction"
  case downloadDirectory = "Manping.downloadDirectory", downloadDanmaku = "Manping.downloadDanmaku"
  case downloadNamingTemplate = "Manping.downloadNamingTemplate"
  case filterAISubtitle = "Manping.filterAISubtitle", openDownloadFolder = "Manping.openDownloadFolder"
  case externalBBDown = "Manping.externalBBDown", copyDownloadCommand = "Manping.copyDownloadCommand", bbdownPath = "Manping.bbdownPath"
  case navPopular = "Manping.navPopular", navMoment = "Manping.navMoment"
  case navVideo = "Manping.navVideo", navLive = "Manping.navLive", navAnime = "Manping.navAnime", navCinema = "Manping.navCinema", navArticle = "Manping.navArticle"
  case scrollAcceleration = "Manping.scrollAcceleration", searchSuggestions = "Manping.searchSuggestions"
  case playerControlBarPosition = "Manping.playerControlBarPosition", playerControlBarIdleDelay = "Manping.playerControlBarIdleDelay"
  case playerControlBarChapters = "Manping.playerControlBarChapters", playerArrowAction = "Manping.playerArrowAction"
  case notifications = "Manping.notifications", momentNotifications = "Manping.momentNotifications", logLevel = "Manping.mpvLogLevel"
  case liveNotifications = "Manping.liveNotifications", dockBadge = "Manping.dockBadge", menuBarItem = "Manping.menuBarItem"
  case cdnAuto = "Manping.cdnAuto", cdnMultiSource = "Manping.cdnMultiSource", cdnStallRecovery = "Manping.cdnStallRecovery"
  case cdnRefresh = "Manping.cdnRefresh", smartCache = "Manping.smartCache", adaptiveQuality = "Manping.adaptiveQuality"
  case lowDataMode = "Manping.lowDataMode"
  case powerSavingMode = "Manping.powerSavingMode", powerSavingDanmaku60 = "Manping.powerSavingDanmaku60"
  case powerSavingStrong = "Manping.powerSavingStrong", powerSavingLowerQuality = "Manping.powerSavingLowerQuality"
}
public enum MacSettingValue: Sendable, Equatable, Codable {
  case bool(Bool), number(Double), text(String)
  private enum CodingKeys: String, CodingKey, CaseIterable { case type, value }
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    guard try exactCodingKeys(in: decoder) == Set(CodingKeys.allCases.map(\.rawValue)) else {
      throw DecodingError.dataCorruptedError(forKey: .type, in: container,
        debugDescription: "A setting value must contain exactly type and value.")
    }
    switch try container.decode(String.self, forKey: .type) {
    case "bool": self = .bool(try container.decode(Bool.self, forKey: .value))
    case "number": self = .number(try container.decode(Double.self, forKey: .value))
    case "text": self = .text(try container.decode(String.self, forKey: .value))
    case let type: throw DecodingError.dataCorruptedError(forKey: .type, in: container,
      debugDescription: "Unknown setting value type: \(type).")
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .bool(let value): try container.encode("bool", forKey: .type); try container.encode(value, forKey: .value)
    case .number(let value): try container.encode("number", forKey: .type); try container.encode(value, forKey: .value)
    case .text(let value): try container.encode("text", forKey: .type); try container.encode(value, forKey: .value)
    }
  }
}
public enum MacSettingControl: Sendable {
  case toggle, choice([MacSettingChoice]), number(ClosedRange<Double>, step: Double), text, color, directory, executable
}
public struct MacSettingChoice: Sendable {
  public let value: MacSettingValue
  public let title: String
  public init(_ value: MacSettingValue, _ title: String) { self.value = value; self.title = title }
}
public struct MacSettingDescriptor: Identifiable, Sendable {
  public var id: MacSettingKey { key }
  public let key: MacSettingKey
  public let group: MacSettingGroup
  /// The titled section inside the group (one card in the redesigned settings window).
  public let section: String
  public let title: String
  /// One sentence ending with 。 that says what happens; may be empty.
  public let detail: String
  public let control: MacSettingControl
  public let defaultValue: MacSettingValue
  public var hidden = false
  init(_ key: MacSettingKey, _ group: MacSettingGroup, _ section: String, _ title: String, _ detail: String = "",
    _ control: MacSettingControl, _ defaultValue: MacSettingValue, hidden: Bool = false) {
    self.key = key; self.group = group; self.section = section; self.title = title; self.detail = detail
    self.control = control; self.defaultValue = defaultValue; self.hidden = hidden
  }
}
/// 「打开视频时」: one choice in the settings window, stored in the two original keys
/// (`integratedPlayer` and `displayMode`) so the saved values keep their meaning.
public enum MacOpenMode: String, CaseIterable, Sendable {
  case mainWindow, fullScreen, compact, detached
  public var title: String {
    switch self {
    case .mainWindow: "在主窗口"
    case .fullScreen: "全屏"
    case .compact: "小窗"
    case .detached: "独立窗口"
    }
  }
  public init(_ settings: MacSettings) {
    if !settings.bool(.integratedPlayer) { self = .detached; return }
    switch settings.text(.displayMode) {
    case "fullscreen": self = .fullScreen
    case "compact": self = .compact
    default: self = .mainWindow
    }
  }
  /// The values this choice writes to the two underlying keys.
  public var values: [(MacSettingKey, MacSettingValue)] {
    switch self {
    case .mainWindow: [(.integratedPlayer, .bool(true)), (.displayMode, .text("default"))]
    case .fullScreen: [(.integratedPlayer, .bool(true)), (.displayMode, .text("fullscreen"))]
    case .compact: [(.integratedPlayer, .bool(true)), (.displayMode, .text("compact"))]
    case .detached: [(.integratedPlayer, .bool(false)), (.displayMode, .text("default"))]
    }
  }
}
public enum MacSettingsCatalog {
  private static func options(_ values: [(String, String)]) -> MacSettingControl {
    .choice(values.map { MacSettingChoice(.text($0.0), $0.1) })
  }
  /// UserDefaults keys of removed settings. They are never read and never deleted, so values
  /// saved by an older build stay intact.
  public static let retiredKeys: Set<String> = [
    "Manping.d3d11", "Manping.d3d12", "Manping.nvdec", "Manping.vulkan", "Manping.topNavigation",
  ]
  /// Shown together as the single 「打开视频时」 choice (`MacOpenMode`) instead of two rows.
  public static let openModeKeys: Set<MacSettingKey> = [.integratedPlayer, .displayMode]
  public static let playerBarKeys: Set<MacSettingKey> = [
    .playerControlBarPosition, .playerControlBarIdleDelay, .playerControlBarChapters,
    .stepForward, .stepBackward, .playerArrowAction, .bottomProgress,
  ]
  public static let descriptors: [MacSettingDescriptor] = [
    // 通用：启动和打开行为；另外两个入口（推荐过滤、iCloud 同步）由导航层挂在同一分类下。
    .init(.liveWebPlayer, .general, "行为", "在浏览器中打开直播间", "点按直播卡片时打开哔哩哔哩网页，而不是在满屏中播放。", .toggle, .bool(false)),
    .init(.integratedPlayer, .general, "行为", "在主窗口中播放", "关闭后视频在独立窗口中播放。", .toggle, .bool(true)),
    .init(.displayMode, .general, "行为", "播放显示模式", "打开视频时窗口的样子。", options([("default", "默认"), ("fullscreen", "全屏"), ("compact", "小窗")]), .text("default")),
    // 用户界面
    .init(.theme, .interface, "外观", "外观", "", options([("跟随系统", "跟随系统"), ("浅色", "浅色"), ("深色", "深色")]), .text("跟随系统")),
    .init(.accentColor, .interface, "外观", "主题色", "按钮、选中态、强调元素和状态反馈都使用这个颜色。", .color, .text(AppAccentColor.defaultHex)),
    .init(.navPopular, .interface, "导航", "首页", "", .toggle, .bool(true)),
    .init(.navVideo, .interface, "导航", "分区", "", .toggle, .bool(true)),
    .init(.navLive, .interface, "导航", "直播", "", .toggle, .bool(true)),
    .init(.navAnime, .interface, "导航", "番剧", "", .toggle, .bool(true)),
    .init(.navCinema, .interface, "导航", "影视", "", .toggle, .bool(true)),
    .init(.navArticle, .interface, "导航", "专栏", "", .toggle, .bool(true)),
    .init(.navMoment, .interface, "导航", "动态", "", .toggle, .bool(true)),
    .init(.searchSuggestions, .interface, "搜索与滚动", "显示搜索建议", "在搜索框下方列出热搜和输入补全。", .toggle, .bool(false)),
    .init(.scrollAcceleration, .interface, "搜索与滚动", "滚动加速", "连续转动鼠标滚轮时滚得更快，触控板和惯性滚动不受影响。", .toggle, .bool(true)),
    // 控制：控制条的样式与按键行为集中在一个分类，避免在「用户界面」里混放。
    .init(.playerControlBarPosition, .controls, "播放控制条", "样式", "三种位置都覆盖在画面上，不改变视频尺寸。", options([("floating", "浮动"), ("top", "顶部"), ("bottom", "底部")]), .text("floating")),
    .init(.playerControlBarIdleDelay, .controls, "播放控制条", "自动隐藏延迟", "鼠标停止移动且不在控制条上时，等待这么久后隐藏。", .number(0.5...10, step: 0.5), .number(2.5)),
    .init(.playerControlBarChapters, .controls, "播放控制条", "在进度条中显示章节", "章节列表和书签入口仍保留。", .toggle, .bool(true)),
    .init(.stepForward, .controls, "播放控制条", "快进时长（秒）", "按右方向键时前进的秒数。", .number(1...600, step: 1), .number(30)),
    .init(.stepBackward, .controls, "播放控制条", "快退时长（秒）", "按左方向键时后退的秒数。", .number(1...600, step: 1), .number(10)),
    .init(.playerArrowAction, .controls, "播放控制条", "左右方向键功能", "Shift + 左右方向键仍用于调整倍速。", options([("seek", "快退 / 快进"), ("speed", "减速 / 加速")]), .text("seek")),
    .init(.bottomProgress, .controls, "播放控制条", "控件隐藏时显示细进度条", "播放控件隐藏后，画面底边保留一条进度。", .toggle, .bool(true)),
    // 播放
    .init(.quality, .playback, "画质与音质", "首选画质", "视频没有这一档时选用最接近的画质。", .choice([MacSettingChoice(.number(0), "自动（沿用上次）"), MacSettingChoice(.number(127), "最高画质"), MacSettingChoice(.number(120), "4K 优先"), MacSettingChoice(.number(80), "1080P 优先"), MacSettingChoice(.number(64), "720P")]), .number(0)),
    .init(.codec, .playback, "画质与音质", "首选编码", "视频提供这种编码时优先使用它。", options([("h264", "H.264"), ("hevc", "HEVC"), ("av1", "AV1")]), .text("h264")),
    .init(.audioQuality, .playback, "画质与音质", "首选音质", "只选择当前视频实际提供的音轨；播放时也可以单独切换。", options([("auto", "自动"), ("hires", "Hi-Res 优先"), ("flac", "FLAC 优先"), ("dolby", "杜比优先"), ("aac", "AAC")]), .text("auto")),
    .init(.volumeNormalization, .playback, "画质与音质", "音量均衡", "把不同视频的响度调到接近的水平，避免一集很轻、下一集很响。「动态压缩」还会抬高很小的声音，适合对白轻、环境音大的视频；直播固定使用动态压缩。", options([("off", "关闭"), ("loudness", "统一响度"), ("dynamic", "动态压缩")]), .text("off")),
    .init(.videoSmoothMotion, .playback, "画面与全屏", "画面平滑", "适合外接 60 Hz 屏幕播放 24 / 25 帧视频；按屏幕节奏重采样音频并混合相邻帧，可能略软，直播或音画不同步时请关闭。", .toggle, .bool(false)),
    .init(.fullscreenSurround, .playback, "画面与全屏", "全屏时画面四周", "只影响全屏，窗口内仍显示氛围色。", options([("black", "纯黑"), ("ambient", "氛围色")]), .text("black")),
    .init(.temporarySpeed, .playback, "进度与倍速", "长按倍速", "在画面上按住时临时加速，松开后恢复原速。", .number(1.1...4, step: 0.1), .number(3)),
    .init(.globalSpeed, .playback, "进度与倍速", "记住倍速", "之后打开的视频都使用默认倍速。", .toggle, .bool(true)),
    .init(.speed, .playback, "进度与倍速", "默认倍速", "开启「记住倍速」后生效。", .number(0.25...4, step: 0.25), .number(1)),
    .init(.volume, .playback, "进度与倍速", "默认音量", "新打开的视频从这个音量开始。", .number(0...100, step: 5), .number(80)),
    .init(.autoNext, .playback, "连续播放", "播完后自动播放下一个", "关闭后停在结尾：不出现倒计时，也不会自动切换到列表、合集、相关或下一集。分P之间的连播由「分P投稿自动连播」单独控制。", .toggle, .bool(true)),
    .init(.autoNextPart, .playback, "连续播放", "分P投稿自动连播", "多分P投稿在P与P之间自动连播。关闭后停在每个P的结尾等手动选择，不跳过剩余P；最后一个P之后播什么由「播完后自动播放下一个」决定。", .toggle, .bool(true)),
    .init(.skipNextPrompt, .playback, "连续播放", "直接播放下一个", "不显示 8 秒倒计时提示。", .toggle, .bool(false)),
    .init(.autoNextRelated, .playback, "连续播放", "列表播完后播放相关推荐", "当前列表结束后继续播放推荐视频。", .toggle, .bool(false)),
    .init(.endWithPlaylist, .playback, "连续播放", "列表播完后停止", "不进入列表之外的推荐视频。", .toggle, .bool(true)),
    .init(.autoSkipClips, .playback, "历史与续播", "自动跳过片头片尾", "标注了片头片尾的番剧直接跳过；关闭时显示「跳过」按钮。", .toggle, .bool(false)),
    .init(.autoLoadHistory, .playback, "历史与续播", "从上次看到的位置继续", "打开番剧和影视时从账号记录的进度开始播放。", .toggle, .bool(true)),
    .init(.powerSavingMode, .playback, "省电", "省电模式", "只调整弹幕和画面处理，不影响解码、加载与缓冲。", options([(PowerSavingMode.auto.rawValue, "自动（用电池或机身发热时）"), (PowerSavingMode.always.rawValue, "始终"), (PowerSavingMode.off.rawValue, "关闭")]), .text(PowerSavingMode.auto.rawValue)),
    .init(.powerSavingDanmaku60, .playback, "省电", "省电时弹幕最高 60 帧", "120 Hz 屏幕上肉眼差别很小，GPU 占用约减半。", .toggle, .bool(true)),
    .init(.powerSavingStrong, .playback, "省电", "低电量模式或严重发热时进一步省电", "同屏弹幕最多 40 行，播放舞台的背景改为纯色。", .toggle, .bool(true)),
    .init(.powerSavingLowerQuality, .playback, "省电", "省电时降低画面处理质量", "改用 mpv 的 fast 配置：缩放和去色带更简单，画面略软，GPU 占用更低。下一个视频起生效。", .toggle, .bool(false)),
    // 弹幕：外观与显示/屏蔽分开，屏蔽编辑器和显示区域各归其位。
    .init(.danmakuFontSize, .danmaku, "外观", "字号", "", .number(12...48, step: 1), .number(24)),
    .init(.danmakuGlyphStyle, .danmaku, "外观", "描边样式", "自动在 60 Hz 及以下屏幕使用无模糊阴影的描边，减少运动拖影；高刷新率屏幕保留阴影。", options([(DanmakuGlyphStyle.automatic.rawValue, "自动（跟随屏幕）"), (DanmakuGlyphStyle.outline.rawValue, "描边"), (DanmakuGlyphStyle.shadow.rawValue, "描边与阴影")]), .text(DanmakuGlyphStyle.automatic.rawValue)),
    .init(.danmakuOpacity, .danmaku, "外观", "不透明度", "只改变文字，描边保持清晰。", .number(0.2...1, step: 0.05), .number(0.9)),
    .init(.danmakuSpeed, .danmaku, "外观", "速度", "数值越大，弹幕越快划过画面。", .number(0.5...2, step: 0.1), .number(1)),
    .init(.danmakuFrameRate, .danmaku, "外观", "弹幕帧率", "「60 帧」更省电。省电时的上限见 设置 › 播放 › 省电。", options([(DanmakuFrameRate.display, "跟随屏幕"), (DanmakuFrameRate.sixty, "60 帧")]), .text(DanmakuFrameRate.display)),
    .init(.danmakuEnabled, .danmaku, "显示与屏蔽", "打开视频时显示弹幕", "播放时随时可以用 ⇧⌘D 切换。", .toggle, .bool(true)),
    .init(.liveDanmakuAggregation, .danmaku, "显示与屏蔽", "合并重复弹幕", "把统计窗口内相同或相似的普通滚动弹幕合并为「干杯 ×11」；聊天栏仍保留原文。", .toggle, .bool(true)),
    .init(.liveDanmakuAggregationWindow, .danmaku, "显示与屏蔽", "重复弹幕统计窗口", "0.5–60 秒；合并弹幕按媒体时间分段计数，窗口结束后重新计数，暂停时不会因等待而过期。", .number(0.5...60, step: 0.5), .number(1)),
    .init(.liveDanmakuAggregationSimilarity, .danmaku, "显示与屏蔽", "相似弹幕合并阈值", "50%–100%；文本相似度达到该比例的普通滚动弹幕会合并为一条，100% 表示只合并完全相同的弹幕。", .number(0.5...1, step: 0.05), .number(0.8)),
    // 直播
    .init(.livePureMode, .live, "纯享", "纯享模式", "一键关闭下面所有特效和横幅，只看直播画面和弹幕。聊天栏照常显示文字。", .toggle, .bool(false)),
    .init(.liveGiftEffects, .live, "画面特效", "礼物特效", "画面左下角滑入的送礼提示与连击数。", .toggle, .bool(true)),
    .init(.liveGuardEffects, .live, "画面特效", "上舰特效", "开通舰长、提督、总督时的提示。", .toggle, .bool(true)),
    .init(.liveSuperChatEffects, .live, "画面特效", "醒目留言特效", "新醒目留言在画面上的弹出；侧栏的醒目留言条不受影响。", .toggle, .bool(true)),
    .init(.liveLotteryBanner, .live, "画面特效", "抽奖与红包横幅", "天选时刻、人气红包在画面顶部的横幅。", .toggle, .bool(true)),
    .init(.liveInteractNotices, .live, "画面特效", "点赞与进场提示", "聊天栏里的「点了赞」「进入直播间」等提示。", .toggle, .bool(true)),
    .init(.liveHideGifting, .live, "送礼", "屏蔽送礼", "隐藏礼物按钮、聊天栏里的礼物消息和礼物特效。直播间侧栏最下方有同一个开关。", .toggle, .bool(false)),
    .init(.liveAllowPaidGifts, .live, "送礼", "允许送付费礼物", "默认关闭。打开后可以用电池送礼，每次都要在确认框里核对金额；礼物送出后不能退回。", .toggle, .bool(false)),
    .init(.livePaidConfirmThreshold, .live, "送礼", "单次超过以下金额时需要额外勾选确认", "", .number(0...1_000_000_000, step: 100), .number(10000)),
    // 网络
    .init(.lowDataMode, .network, "流量", "低流量模式", "连接开启低数据模式的 Wi‑Fi（如热点）时自动启用；也可打开此项手动强制启用。封面按小图加载、视频最高 720P，并关闭多节点同时缓冲。", .toggle, .bool(false)),
    .init(.cdnAuto, .network, "节点优选", "自动选择最快的节点", "播放前测速候选节点并选用最快的一个，结果按网络记住。", .toggle, .bool(true)),
    .init(.cdnRefresh, .network, "节点优选", "重新测速", "测速结果的有效期，切换网络时总会重新测速。", options([("frequent", "频繁（30 分钟）"), ("balanced", "平衡（90 分钟）"), ("economy", "较少（6 小时）")]), .text("balanced")),
    .init(.cdnStallRecovery, .network, "节点优选", "卡顿时换节点", "缓冲不足或画面卡住时，自动换到其他测速通过的节点。", .toggle, .bool(true)),
    .init(.avoidP2P, .network, "节点优选", "不使用 P2P 节点", "只从普通节点加载视频。", .toggle, .bool(false)),
    .init(.cdnMultiSource, .network, "缓冲", "多节点同时缓冲", "把视频分成小段，从多个节点同时下载并互为备份。", .toggle, .bool(true)),
    .init(.smartCache, .network, "缓冲", "智能缓冲", "按码率和最近的卡顿自动调整预读时长与缓存大小。", .toggle, .bool(true)),
    .init(.adaptiveQuality, .network, "缓冲", "网络较差时降低画质", "多次卡顿且带宽低于当前码率时，自动降低一档画质。", .toggle, .bool(true)),
    // 下载与截图
    .init(.downloadDirectory, .download, "下载", "下载位置", "使用内置的留影引擎下载视频、音频、弹幕和字幕。", .directory, .text("")),
    .init(.downloadNamingTemplate, .download, "下载", "文件名模板", "默认按「【UP 主】投稿名」命名；可用占位符见输入框提示。", .text, .text(DownloadNaming.defaultTemplate)),
    .init(.downloadDanmaku, .download, "下载", "同时下载弹幕", "随视频保存一份 XML 弹幕文件。", .toggle, .bool(false)),
    .init(.filterAISubtitle, .download, "下载", "隐藏 AI 字幕", "下载和选择字幕时不列出 AI 生成的字幕。", .toggle, .bool(true)),
    .init(.openDownloadFolder, .download, "下载", "下载完成后在 Finder 中显示", "", .toggle, .bool(true)),
    .init(.externalBBDown, .download, "BBDown", "使用 BBDown 下载", "", .toggle, .bool(false), hidden: true),
    .init(.copyDownloadCommand, .download, "BBDown", "只拷贝下载命令", "", .toggle, .bool(false), hidden: true),
    .init(.bbdownPath, .download, "BBDown", "BBDown 位置", "", .executable, .text("BBDown"), hidden: true),
    .init(.screenshotDirectory, .download, "截图", "截图位置", "", .directory, .text("")),
    .init(.screenshotFormat, .download, "截图", "格式", "每次截取都生成新文件，不覆盖已有图片。", options([("png", "PNG"), ("jpg", "JPEG")]), .text("png")),
    .init(.screenshotAction, .download, "截图", "截取后", "", options([("save", "仅保存"), ("open", "打开图片"), ("copy", "拷贝图片")]), .text("open")),
    // 通知
    .init(.notifications, .notifications, "系统通知", "允许通知", "每 15 分钟检查一次；首次开启时系统会请求授权。", .toggle, .bool(false)),
    .init(.momentNotifications, .notifications, "系统通知", "关注的 UP 主发布新视频", "每次检查最多通知 3 条。", .toggle, .bool(false)),
    .init(.liveNotifications, .notifications, "系统通知", "关注的主播开播", "每 3 分钟检查一次，点按通知直接进入直播间。", .toggle, .bool(true)),
    .init(.menuBarItem, .notifications, "呈现方式", "在菜单栏中显示", "从菜单栏控制播放、查看开播的主播和固定的直播间。", .toggle, .bool(false)),
    .init(.dockBadge, .notifications, "呈现方式", "在 Dock 图标上显示未读数", "回复、@、赞和私信的未读总数，每 2 分钟更新。", .toggle, .bool(true)),
    // 隐私
    .init(.reportProgress, .privacy, "观看数据", "同步观看进度", "把播放进度写入哔哩哔哩历史记录，在其他设备上接着看。", .toggle, .bool(true)),
    .init(.historySync, .privacy, "观看数据", "在封面上显示观看状态", "从自己的 bili-history 读取已看标记和进度，播放后把进度写回去。", .toggle, .bool(false)),
    .init(.historyServer, .privacy, "观看数据", "服务器地址", "填写 bili-history 的根地址，例如 http://192.168.1.10:8899；留空则不连接。", .text, .text("")),
    .init(.spotlightIndex, .privacy, "本机能力", "聚焦搜索与接力", "看过的内容可在聚焦中搜到（仅本机，90 天后过期），正在看的页面可接力到同一 Apple 账户的其他设备；关闭或退出登录时清除。", .toggle, .bool(true)),
    .init(.liveText, .privacy, "本机能力", "暂停时识别画面文字", "暂停后可直接选中画面中的文字拷贝、查询或翻译，识别在本机完成。", .toggle, .bool(true)),
    // 高级
    .init(.decode, .advanced, "播放引擎 mpv", "解码方式", "「自动」在可用时使用硬件解码（VideoToolbox）。", options([("auto-safe", "自动"), ("videotoolbox", "硬件解码（VideoToolbox）"), ("no", "软件解码")]), .text("auto-safe")),
    .init(.mpvProfile, .advanced, "播放引擎 mpv", "画质配置", "使用 mpv 内置的 high-quality 或 fast 配置。重新打开视频后生效。", options([("high-quality", "高质量"), ("fast", "高性能")]), .text("high-quality")),
    .init(.preciseSeek, .advanced, "播放引擎 mpv", "精确跳转", "对应 mpv 的 hr-seek：开启后拖动进度会落在准确的画面上，但稍慢。", options([("default", "默认"), ("yes", "开启"), ("no", "关闭")]), .text("default")),
    .init(.audioChannels, .advanced, "播放引擎 mpv", "声道", "把输出限制为所选声道布局（mpv audio-channels）。", options([("auto", "自动"), ("stereo", "立体声"), ("5.1", "5.1"), ("7.1", "7.1")]), .text("auto")),
    .init(.audioExclusive, .advanced, "播放引擎 mpv", "独占音频输出", "请求 CoreAudio 独占输出（mpv audio-exclusive），是否支持取决于音频设备。", .toggle, .bool(false)),
    .init(.maxVolume, .advanced, "播放引擎 mpv", "最大音量", "超过 100 时会放大声音，可能失真。", .number(1...200, step: 5), .number(100)),
    .init(.customMpv, .advanced, "播放引擎 mpv", "外部 mpv", "选择 mpv 程序后由它播放，满屏通过 IPC 控制它；留空使用内置播放器。", .executable, .text("")),
    .init(.customLibMpv, .advanced, "播放引擎 mpv", "自定义 libmpv", "选择兼容的 libmpv.dylib，重新打开视频后生效；留空使用内置版本。", .executable, .text("")),
    .init(.cacheMB, .advanced, "缓存", "前向缓存上限（MB）", "mpv demuxer-max-bytes，智能缓冲以此为下限。", .number(1...4096, step: 50), .number(300)),
    .init(.backCacheMB, .advanced, "缓存", "后向缓存上限（MB）", "保留已播放的部分，往回拖动时不用重新下载。", .number(0...4096, step: 50), .number(0)),
    .init(.cacheSeconds, .advanced, "缓存", "预读时长上限（秒）", "mpv demuxer-readahead-secs。", .number(1...3600, step: 30), .number(300)),
    .init(.diskCache, .advanced, "缓存", "使用磁盘缓存", "播放缓冲写入磁盘，减少内存占用。", .toggle, .bool(false)),
    .init(.diskCacheDirectory, .advanced, "缓存", "磁盘缓存位置", "与图片缓存、下载位置分开。", .directory, .text("")),
    .init(.logLevel, .advanced, "日志", "mpv 日志级别", "", options([("no", "关闭"), ("error", "错误"), ("warn", "警告"), ("info", "信息"), ("v", "详细")]), .text("warn")),
  ]
  public static func descriptor(_ key: MacSettingKey) -> MacSettingDescriptor {
    descriptors.first { $0.key == key }!
  }
  /// A group's sections in catalog order, each with its descriptors.
  public static func sections(of group: MacSettingGroup) -> [(title: String, descriptors: [MacSettingDescriptor])] {
    var result: [(title: String, descriptors: [MacSettingDescriptor])] = []
    for descriptor in descriptors where descriptor.group == group && !descriptor.hidden {
      if let index = result.firstIndex(where: { $0.title == descriptor.section }) { result[index].descriptors.append(descriptor) }
      else { result.append((descriptor.section, [descriptor])) }
    }
    return result
  }
}

/// The visible second level of the settings sidebar. Catalog sections are cards; the extra
/// titles are standalone cards or pages that have no `MacSettingKey` of their own. Keeping this
/// map beside the catalog lets the sidebar, search and tests agree on one information architecture.
public enum MacSettingsNavigation {
  /// Titles that are real cards/pages even though no descriptor owns them.
  public static func additionalTitles(for group: MacSettingGroup) -> [String] {
    switch group {
    case .general: ["推荐过滤", "iCloud 同步"]
    case .interface: ["图片缓存"]
    case .network: ["代理"]
    case .advanced: ["备份与恢复"]
    case .ai: ["预设", "默认发送的内容", "对话与保存", "回答风格", "AI 服务"]
    default: []
    }
  }

  /// Every subsection shown under a primary category, in display order.
  public static func sectionTitles(for group: MacSettingGroup) -> [String] {
    let catalog = MacSettingsCatalog.sections(of: group).map(\.title)
    // AI has no catalog descriptors; its cards come from its own stores.
    if group == .ai { return additionalTitles(for: group) }
    return catalog + additionalTitles(for: group).filter { !catalog.contains($0) }
  }
}

/// Preferences only. This store never contains credentials or a download manifest.
public struct MacSettings: Sendable, Equatable {
  private var values: [MacSettingKey: MacSettingValue] = [:]
  public init() {}
  public subscript(_ key: MacSettingKey) -> MacSettingValue { values[key] ?? MacSettingsCatalog.descriptor(key).defaultValue }
  public func bool(_ key: MacSettingKey) -> Bool { if case .bool(let value) = self[key] { value } else { false } }
  public func number(_ key: MacSettingKey) -> Double { if case .number(let value) = self[key] { value } else { 0 } }
  public func text(_ key: MacSettingKey) -> String { if case .text(let value) = self[key] { value } else { "" } }
  @discardableResult public mutating func set(_ key: MacSettingKey, _ value: MacSettingValue,
    capabilities: Set<MacSettingKey>) -> Bool {
    let descriptor = MacSettingsCatalog.descriptor(key)
    guard capabilities.contains(key),
      let normalized = Self.normalize(value, descriptor: descriptor) else { return false }
    values[key] = normalized; return true
  }
  public static func load(from defaults: any PreferencesStore) -> Self {
    var settings = Self()
    for descriptor in MacSettingsCatalog.descriptors {
      guard let raw = defaults.object(forKey: descriptor.key.rawValue) else { continue }
      let value: MacSettingValue?
      if let text = raw as? String { value = .text(text) }
      else if let number = raw as? NSNumber {
        value = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
      } else { value = nil }
      if let value, let normalized = normalize(value, descriptor: descriptor) { settings.values[descriptor.key] = normalized }
    }
    return settings
  }
  public func save(_ key: MacSettingKey, to defaults: any PreferencesStore) {
    if key == .quality, number(.quality) == 0 { defaults.removeObject(forKey: key.rawValue); return }
    switch self[key] {
    case .bool(let value): defaults.set(value, forKey: key.rawValue)
    case .number(let value): defaults.set(value, forKey: key.rawValue)
    case .text(let value): defaults.set(value, forKey: key.rawValue)
    }
  }
  static func normalize(_ value: MacSettingValue, descriptor: MacSettingDescriptor) -> MacSettingValue? {
    switch (descriptor.control, value) {
    case (.toggle, .bool): return value
    case (.choice(let choices), _): return choices.contains { $0.value == value } ? value : nil
    case (.number(let range, _), .number(let number)):
      guard number.isFinite else { return nil }; return .number(min(range.upperBound, max(range.lowerBound, number)))
    case (.text, .text(let value)):
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed.count <= 512, !trimmed.contains("\0"), !trimmed.contains(where: \.isNewline) else { return nil }
      return .text(trimmed)
    case (.color, .text(let hex)):
      guard let normalized = AppAccentColor.normalize(hex) else { return nil }
      return .text(normalized)
    case (.directory, .text(let path)), (.executable, .text(let path)):
      guard path.count <= 4096, !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else { return nil }
      if case .directory = descriptor.control, !path.isEmpty, !path.hasPrefix("/") { return nil }
      if [.customMpv, .customLibMpv].contains(descriptor.key), !path.isEmpty, !path.hasPrefix("/") { return nil }
      return .text(path)
    default: return nil
    }
  }
}

/// A versioned, portable snapshot of preferences only. The allowlist is deliberately explicit:
/// account credentials, AI keys and proxy passwords are not settings in this catalog at all,
/// and the self-hosted history server address is excluded even though it is a preference.
public struct MacSettingsBackup: Codable, Equatable, Sendable {
  public static let schemaVersion = 1
  public static let maximumDataSize = 1_048_576
  public static let backupKeys = MacSettingsCatalog.descriptors.map(\.key).filter { $0 != .historyServer }
  public static let excludedKeys: Set<String> = [MacSettingKey.historyServer.rawValue]

  public let schemaVersion: Int
  public let values: [String: MacSettingValue]
  private enum CodingKeys: String, CodingKey, CaseIterable { case schemaVersion, values }

  public init(settings: MacSettings) {
    self.schemaVersion = Self.schemaVersion
    // Include effective current values, including defaults for keys never saved locally.
    self.values = Dictionary(uniqueKeysWithValues: Self.backupKeys.map { ($0.rawValue, settings[$0]) })
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    guard try exactCodingKeys(in: decoder) == Set(CodingKeys.allCases.map(\.rawValue)) else {
      throw MacSettingsBackupError.malformedBackup("顶层必须且只能包含 schemaVersion 和 values。")
    }
    let version = try container.decode(Int.self, forKey: .schemaVersion)
    guard version == Self.schemaVersion else {
      throw MacSettingsBackupError.unsupportedSchemaVersion(version)
    }
    let values = try container.decode([String: MacSettingValue].self, forKey: .values)
    var validated: [String: MacSettingValue] = [:]
    for (rawKey, value) in values {
      guard let key = Self.backupKeys.first(where: { $0.rawValue == rawKey }) else {
        throw MacSettingsBackupError.unknownSettingKey(rawKey)
      }
      // Use the same rules as loading and editing, but never silently clamp a backup value.
      // Only canonical values accepted by the current catalog may cross the trust boundary.
      guard let normalized = MacSettings.normalize(value, descriptor: MacSettingsCatalog.descriptor(key)),
        normalized == value else {
        throw MacSettingsBackupError.invalidSettingValue(rawKey)
      }
      validated[rawKey] = normalized
    }
    self.schemaVersion = version
    self.values = validated
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(schemaVersion, forKey: .schemaVersion)
    try container.encode(values, forKey: .values)
  }

  /// Values in catalog order, so an import is deterministic and can be preflighted as a batch.
  public var settingValues: [(key: MacSettingKey, value: MacSettingValue)] {
    Self.backupKeys.compactMap { key in values[key.rawValue].map { (key, $0) } }
  }

  public func encodedData() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(self)
    guard data.count <= Self.maximumDataSize else {
      throw MacSettingsBackupError.dataTooLarge(limit: Self.maximumDataSize)
    }
    return data
  }

  public static func decode(data: Data) throws -> Self {
    guard data.count <= maximumDataSize else { throw MacSettingsBackupError.dataTooLarge(limit: maximumDataSize) }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  /// Check the file size before reading it, then validate the complete document before returning.
  public static func read(from url: URL) throws -> Self {
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    if let size, size > maximumDataSize { throw MacSettingsBackupError.dataTooLarge(limit: maximumDataSize) }
    return try decode(data: Data(contentsOf: url, options: .mappedIfSafe))
  }
}

public enum MacSettingsBackupError: Error, Equatable, Sendable, LocalizedError {
  case unsupportedSchemaVersion(Int)
  case dataTooLarge(limit: Int)
  case unknownSettingKey(String)
  case invalidSettingValue(String)
  case malformedBackup(String)

  public var errorDescription: String? {
    switch self {
    case .unsupportedSchemaVersion(let version):
      "不支持版本 \(version) 的设置备份；当前版本为 \(MacSettingsBackup.schemaVersion)。"
    case .dataTooLarge(let limit): "设置备份超过 \(limit) 字节（1 MiB）上限。"
    case .unknownSettingKey(let key): "备份包含不允许或不支持的设置项「\(key)」。"
    case .invalidSettingValue(let key): "设置项「\(key)」的类型或值无效。"
    case .malformedBackup(let detail): "设置备份格式无效：\(detail)"
    }
  }
}

extension MacSettings {
  /// Commits one field on top of what is stored now, not on an older in-memory copy, so a
  /// value another part of the app saved meanwhile (the player's codec choice, for example)
  /// is kept. Returns the merged settings, or nil when the key or value is not accepted.
  public static func committing(_ key: MacSettingKey, _ value: MacSettingValue, capabilities: Set<MacSettingKey>,
    to defaults: any PreferencesStore
  ) -> MacSettings? {
    var latest = load(from: defaults)
    guard latest.set(key, value, capabilities: capabilities) else { return nil }
    latest.save(key, to: defaults)
    return latest
  }

  /// Commits many fields on top of what is stored now, all or nothing. A key the catalog rejects
  /// aborts the whole batch before anything is written: a document that was applied halfway is
  /// indistinguishable from a merge bug, and the next publish would spread it to every device.
  public static func committingBatch(_ values: [MacSettingKey: MacSettingValue],
    capabilities: Set<MacSettingKey>, to defaults: any PreferencesStore) -> MacSettings? {
    var latest = load(from: defaults)
    let ordered = values.sorted { $0.key.rawValue < $1.key.rawValue }
    for (key, value) in ordered {
      guard latest.set(key, value, capabilities: capabilities) else { return nil }
    }
    for (key, _) in ordered { latest.save(key, to: defaults) }
    return latest
  }
}

extension MacSettingDescriptor {
  /// The accepted range and step of a number setting; nil for other controls.
  public var numberRange: (range: ClosedRange<Double>, step: Double)? {
    if case .number(let range, let step) = control { return (range, step) }
    return nil
  }
}

/// Fields a viewer actually changed in a panel that shows only some settings (the player's
/// danmaku panel). Closing the panel commits these and nothing else, so opening and closing
/// it never rewrites a stored value it merely displayed.
public struct MacSettingsEdits: Sendable, Equatable {
  private var values: [MacSettingKey: MacSettingValue] = [:]
  public init() {}
  public var isEmpty: Bool { values.isEmpty }
  public mutating func record(_ key: MacSettingKey, _ value: MacSettingValue) { values[key] = value }
  public mutating func removeAll() { values = [:] }
  /// The edited fields whose value differs from `stored`, in catalog order.
  public func changes(from stored: MacSettings) -> [(key: MacSettingKey, value: MacSettingValue)] {
    MacSettingsCatalog.descriptors.compactMap { descriptor in
      guard let value = values[descriptor.key], stored[descriptor.key] != value else { return nil }
      return (descriptor.key, value)
    }
  }
}

/// A notification payload holds public display data, never credentials or request URLs.
public struct M7MomentNotification: Sendable, Equatable {
  public let id: String
  public let title: String
  public let publisher: String
  public let page: String
  public let mediaID: String
  public init(id: String, title: String, publisher: String, page: String, mediaID: String) {
    self.id = id; self.title = title; self.publisher = publisher; self.page = page; self.mediaID = mediaID
  }
}

/// Followed rooms going live. The first check only records who is already live, so launching
/// the app never floods; afterwards a room that was not live last time is new (at most three
/// per check). Rooms that went offline drop out, so their next broadcast notifies again.
public enum M7LiveNotificationPolicy {
  public static func plan(_ live: [M7MomentNotification], previousIDs: [String]?)
    -> (notifications: [M7MomentNotification], rememberedIDs: [String]) {
    var seen = Set<String>()
    let current = live.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    let remembered = Array(current.map(\.id).prefix(200))
    guard let previousIDs else { return ([], remembered) }
    let previous = Set(previousIDs)
    return (Array(current.filter { !previous.contains($0.id) }.prefix(3)), remembered)
  }
}

/// Mirrors NotificationViewModel: inspect the first three moments and remember at most ten IDs.
public enum M7MomentNotificationPolicy {
  public static func plan(_ moments: [M7MomentNotification], previousIDs: [String])
    -> (notifications: [M7MomentNotification], rememberedIDs: [String]) {
    var ids = Set<String>()
    let latest = Array(moments.prefix(3)).filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
    let notifications = latest.filter { !previousIDs.contains($0.id) }
    var remembered = latest.map(\.id)
    for id in previousIDs where !id.isEmpty && !remembered.contains(id) {
      if remembered.count == 10 { break }
      remembered.append(id)
    }
    return (notifications, remembered)
  }
}

public struct LiveEffectiveSettings: Sendable, Equatable {
  public let giftMessages: Bool
  public let giftEffects: Bool
  public let guardEffects: Bool
  public let superChatEffects: Bool
  public let lotteryBanner: Bool
  public let interactNotices: Bool
  public init(_ settings: MacSettings) {
    let effects = !settings.bool(.livePureMode)
    giftMessages = !settings.bool(.liveHideGifting)
    giftEffects = effects && giftMessages && settings.bool(.liveGiftEffects)
    guardEffects = effects && settings.bool(.liveGuardEffects)
    superChatEffects = effects && settings.bool(.liveSuperChatEffects)
    lotteryBanner = effects && settings.bool(.liveLotteryBanner)
    interactNotices = effects && settings.bool(.liveInteractNotices)
  }
}
extension MacSettings {
  public var liveEffective: LiveEffectiveSettings { LiveEffectiveSettings(self) }
  public func liveGiftPolicy(fixedGoldPrices: [Int64: Int64] = [:]) -> LiveGiftPolicy {
    LiveGiftPolicy(allowPaid: bool(.liveAllowPaidGifts),
      extraConfirmationThreshold: Int64(number(.livePaidConfirmThreshold)), fixedGoldPrices: fixedGoldPrices)
  }
}
