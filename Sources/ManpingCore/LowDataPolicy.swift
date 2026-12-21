import Foundation

/// 低流量模式 (设置 › 网络 › 流量). The app's manual switch and the system Low Data Mode
/// (`NWPath.isConstrained`, per Wi-Fi network) both enable the same savings; the stored
/// 「首选画质」 is never rewritten, so turning the mode off restores the user's prior choice.
public enum LowDataPolicy {
  /// B站画质档位 64 = 720P.
  public static let videoQualityCeiling = 64
  /// 同画质下体积大致是 AV1 < HEVC < H.264. Only streams the device can decode in hardware
  /// survive `PlaybackSelector`'s filter, so an unsupported codec simply falls through to the next.
  public static let efficientCodecOrder: [PlaybackCodec] = [.av1, .hevc, .h264]
  /// AAC carries the lowest bitrate of the offered audio tracks (Hi-Res / FLAC / Dolby are far larger).
  private static let lowDataAudio: PlaybackAudioPreference = .aac
  /// B站图片 CDN 把尺寸后缀写在文件名之后，例如 `xxx.jpg@400w_225h_1c.webp`。
  private static let coverRendition = "@320w.webp"
  private static let avatarRendition = "@80w_80h.webp"

  public static func enabled(_ settings: MacSettings, systemLowData: Bool = false) -> Bool {
    systemLowData || settings.bool(.lowDataMode)
  }

  /// The extra ceiling playback applies while saving data; nil means no change.
  public static func qualityCeiling(_ settings: MacSettings, systemLowData: Bool = false) -> Int? {
    enabled(settings, systemLowData: systemLowData) ? videoQualityCeiling : nil
  }

  /// Preferred encoding order while saving data; nil keeps the user's 「首选编码」.
  public static func codecOrder(_ settings: MacSettings, systemLowData: Bool = false) -> [PlaybackCodec]? {
    enabled(settings, systemLowData: systemLowData) ? efficientCodecOrder : nil
  }

  /// Downgrade 「首选音质」 to AAC while saving data; nil keeps the user's choice.
  public static func audioCeiling(_ settings: MacSettings, systemLowData: Bool = false) -> PlaybackAudioPreference? {
    enabled(settings, systemLowData: systemLowData) ? lowDataAudio : nil
  }

  /// VOD danmaku is re-fetched every minute by default; a longer interval saves repeat requests.
  public static let danmakuRefreshInterval: TimeInterval = 5 * 60
  public static func danmakuRefreshSeconds(
    _ settings: MacSettings, systemLowData: Bool = false
  ) -> TimeInterval? {
    enabled(settings, systemLowData: systemLowData) ? danmakuRefreshInterval : nil
  }

  /// Skip the pre-play CDN byte-range benchmark and start on the issued node directly.
  public static func skipCDNBenchmark(_ settings: MacSettings, systemLowData: Bool = false) -> Bool {
    enabled(settings, systemLowData: systemLowData)
  }

  /// B站直播画质 150 = 高清 (roughly 720P); the stored 直播画质 is never rewritten.
  public static let liveQualityCap = 150
  public static func liveQualityCeiling(
    _ settings: MacSettings, systemLowData: Bool = false
  ) -> Int? {
    enabled(settings, systemLowData: systemLowData) ? liveQualityCap : nil
  }

  /// 直播弹幕与礼物共用一条 WebSocket 长连接，鉴权包没有消息类型订阅字段，无法只停其中一类。
  /// 低流量模式下干脆不建立这条连接，省下弹幕、礼物与 30 秒心跳的全部流量。
  public static func skipLiveChat(_ settings: MacSettings, systemLowData: Bool = false) -> Bool {
    enabled(settings, systemLowData: systemLowData)
  }

  /// A smaller rendition of a Bilibili cover or avatar, or nil when the URL is not one we may
  /// resize. Emotes, subtitles, video shots and other CDN assets keep their original URL: their
  /// dimensions are semantic and shrinking them would change what they mean.
  public static func smallImageURL(for url: URL) -> URL? {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = url.host?.lowercased(),
      host.hasSuffix(".hdslb.com") || host.hasSuffix(".biliimg.com"),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let path = url.path
    let isAvatar = path.contains("/face/")
    let isCover = ["/archive/", "/album/", "/live/", "/video/"].contains { path.contains($0) }
    guard isAvatar || isCover else { return nil }
    // Replace an existing rendition instead of stacking a second one onto it.
    let base = components.percentEncodedPath
      .split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)[0]
    components.percentEncodedPath = base + (isAvatar ? avatarRendition : coverRendition)
    return components.url
  }
}
