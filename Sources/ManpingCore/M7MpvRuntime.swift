import Foundation

/// Public mpv properties shared by embedded libmpv and JSON IPC.
public enum MpvRuntimePlan {
  /// EBU R128 target for on-demand videos: streaming loudness with true-peak headroom.
  static let loudnessFilter = "loudnorm=I=-16:TP=-1.5:LRA=11"
  /// Live streams use the sample-by-sample compressor: no measurement window and no ramp-up.
  static let dynamicFilter = "dynaudnorm=f=250:g=15"

  /// Session subtitle offset in seconds. mpv treats a positive `sub-delay` as showing
  /// subtitles later; the UI uses 0.1 s steps and keeps the value within ±10 s.
  public static func subtitleDelay(_ seconds: Double) -> Double? {
    guard seconds.isFinite else { return nil }
    let rounded = (min(10, max(-10, seconds)) * 10).rounded() / 10
    return abs(rounded) < 0.05 ? 0 : rounded
  }

  /// Properties mirrored from an external mpv over JSON IPC. The first eight drive playback UI;
  /// the rest keep the shared player settings observable across the IPC boundary.
  public static let ipcObservedProperties = [
    "time-pos", "duration", "pause", "idle-active", "eof-reached", "speed", "volume",
    "chapter-list", "sub-delay", "aid", "sid", "af", "glsl-shaders",
  ]

  /// The `af` chain behind 音量均衡, or nil when it is off.
  public static func audioFilter(_ settings: MacSettings, live: Bool = false) -> String? {
    switch settings.text(.volumeNormalization) {
    case "loudness": return live ? dynamicFilter : loudnessFilter
    case "dynamic": return dynamicFilter
    default: return nil
    }
  }

  public static func properties(_ settings: MacSettings, live: Bool = false) -> [(String, String)] {
    var result = [
      ("audio-exclusive", settings.bool(.audioExclusive) ? "yes" : "no"),
      ("af", audioFilter(settings, live: live) ?? ""),
      ("video-sync", settings.bool(.videoSmoothMotion) ? "display-resample" : "audio"),
      ("interpolation", settings.bool(.videoSmoothMotion) ? "yes" : "no"),
      ("tscale", "oversample"),
      ("hr-seek", settings.text(.preciseSeek)),
      ("demuxer-cache-dir", settings.text(.diskCacheDirectory)),
      ("demuxer-cache-unlink-files", "immediate"),
      ("cache-on-disk", settings.bool(.diskCache) ? "yes" : "no"),
    ]
    if !settings.bool(.diskCache) { result.removeAll { $0.0 == "demuxer-cache-dir" } }
    return result
  }
  public static func seek(_ seconds: Double, precise: Bool) -> [String]? {
    guard seconds.isFinite else { return nil }
    return ["seek", String(max(0, seconds)), precise ? "absolute+exact" : "absolute+keyframes"]
  }
  public static func ipcData(command: [String], requestID: Int) throws -> Data {
    guard !command.isEmpty, command.count <= 32, command.allSatisfy({
      $0.utf8.count <= 131_072 && !$0.contains("\0")
    }), requestID >= 0 else { throw BiliError.invalidResponse("Invalid mpv IPC command") }
    var result = try JSONSerialization.data(withJSONObject: ["command": command, "request_id": requestID])
    result.append(10)
    return result
  }
}
