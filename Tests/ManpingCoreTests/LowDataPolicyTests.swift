import Foundation
import XCTest
@testable import ManpingCore

final class LowDataPolicyTests: XCTestCase {
  func testSettingIsANetworkToggleDefaultingToOff() {
    XCTAssertEqual(MacSettingKey.lowDataMode.rawValue, "Manping.lowDataMode")
    XCTAssertEqual(MacSettings()[.lowDataMode], .bool(false))
    XCTAssertFalse(LowDataPolicy.enabled(MacSettings()))
    XCTAssertNil(LowDataPolicy.qualityCeiling(MacSettings()))
    let sections = MacSettingsCatalog.sections(of: .network)
    XCTAssertEqual(sections.first?.title, "流量")
    XCTAssertEqual(sections.first?.descriptors.map(\.key), [.lowDataMode])
    XCTAssertEqual(MacSettingsCatalog.descriptor(.lowDataMode).defaultValue, .bool(false))
  }

  func testToggleIsValidatedAndDrivesTheCeiling() {
    var settings = MacSettings()
    XCTAssertFalse(settings.set(.lowDataMode, .text("yes"), capabilities: [.lowDataMode]))
    XCTAssertTrue(settings.set(.lowDataMode, .bool(true), capabilities: [.lowDataMode]))
    XCTAssertTrue(LowDataPolicy.enabled(settings))
    XCTAssertEqual(LowDataPolicy.qualityCeiling(settings), 64)
    XCTAssertTrue(settings.set(.lowDataMode, .bool(false), capabilities: [.lowDataMode]))
    XCTAssertNil(LowDataPolicy.qualityCeiling(settings))
  }

  func testCeilingLimitsPlaybackWithoutRewritingStoredQuality() throws {
    let audioURL = URL(string: "https://cdn.example/audio")!
    let manifest = PlaybackManifest(video: [116, 80, 64, 32].map {
      MediaStream(quality: $0, codec: "avc1", url: URL(string: "https://cdn.example/v\($0)")!,
        bandwidth: $0 * 100, label: "v\($0)")
    }, audio: [MediaStream(quality: 30280, codec: "mp4a", url: audioURL, bandwidth: 50, label: "Audio")],
      duration: 30)
    XCTAssertEqual(try PlaybackSelector.select(manifest).video.quality, 116)
    let capped = PlaybackPreferences(quality: 127, lastQuality: 116, qualityCeiling: 64)
    XCTAssertEqual(try PlaybackSelector.select(manifest, preferences: capped).video.quality, 64)
    // The ceiling never raises a lower explicit choice, and it also follows 沿用上次.
    let lower = PlaybackPreferences(quality: 32, qualityCeiling: 64)
    XCTAssertEqual(try PlaybackSelector.select(manifest, preferences: lower).video.quality, 32)
    let remembered = PlaybackPreferences(lastQuality: 80, qualityCeiling: 64)
    XCTAssertEqual(try PlaybackSelector.select(manifest, preferences: remembered).video.quality, 64)
    XCTAssertEqual(capped.quality, 127)
    XCTAssertEqual(capped.lastQuality, 116)
  }

  func testLowDataSuppliesCodecOrderAndAACCeiling() {
    var settings = MacSettings()
    XCTAssertNil(LowDataPolicy.codecOrder(settings))
    XCTAssertNil(LowDataPolicy.audioCeiling(settings))
    XCTAssertTrue(settings.set(.lowDataMode, .bool(true), capabilities: [.lowDataMode]))
    XCTAssertEqual(LowDataPolicy.codecOrder(settings), [.av1, .hevc, .h264])
    XCTAssertEqual(LowDataPolicy.audioCeiling(settings), .aac)
    XCTAssertTrue(settings.set(.lowDataMode, .bool(false), capabilities: [.lowDataMode]))
    XCTAssertNil(LowDataPolicy.codecOrder(settings))
    XCTAssertNil(LowDataPolicy.audioCeiling(settings))
  }

  func testCodecOrderPicksSmallestAvailableThenFallsBack() throws {
    let audio = MediaStream(quality: 30280, codec: "mp4a",
      url: URL(string: "https://cdn.example/a")!, bandwidth: 64, label: "Audio")
    func video(_ codecID: Int, _ codec: String) -> MediaStream {
      MediaStream(quality: 64, codec: codec, url: URL(string: "https://cdn.example/v\(codecID)")!,
        bandwidth: 1000, label: "v\(codecID)", codecID: codecID)
    }
    let manifest = PlaybackManifest(video: [video(7, "avc1"), video(12, "hvc1"), video(13, "av01")],
      audio: [audio], duration: 30)
    let saver = PlaybackPreferences(codecOrder: LowDataPolicy.efficientCodecOrder)
    // All hardware-decodable: AV1 wins regardless of bandwidth or the user's 首选编码.
    let all = try PlaybackSelector.select(manifest, preferences: saver, supportsHardware: { _ in true })
    XCTAssertEqual(all.video.codec, "av01")
    // Without AV1 decoding, HEVC is the next best; with neither, H.264.
    let noAV1 = try PlaybackSelector.select(manifest, preferences: saver,
      supportsHardware: { $0 != .av1 })
    XCTAssertEqual(noAV1.video.codec, "hvc1")
    let h264Only = try PlaybackSelector.select(manifest, preferences: saver,
      supportsHardware: { $0 == .h264 })
    XCTAssertEqual(h264Only.video.codec, "avc1")
    // With the mode off, the user's own 首选编码 applies again.
    let normal = try PlaybackSelector.select(manifest,
      preferences: PlaybackPreferences(codec: .hevc), supportsHardware: { _ in true })
    XCTAssertEqual(normal.video.codec, "hvc1")
  }

  func testAudioCeilingDowngradesButKeepsExplicitTrack() throws {
    func audio(_ quality: Int, _ codec: String) -> MediaStream {
      MediaStream(quality: quality, codec: codec, url: URL(string: "https://cdn.example/a\(quality)")!,
        bandwidth: 1000, label: "a\(quality)")
    }
    let aac = audio(30280, "mp4a")
    let hires = audio(30251, "flac")
    let dolby = audio(30250, "ec-3")
    let manifest = PlaybackManifest(video: [
      MediaStream(quality: 64, codec: "avc1", url: URL(string: "https://cdn.example/v")!,
        bandwidth: 1000, label: "v"),
    ], audio: [aac, hires, dolby], duration: 30)
    let downgraded = PlaybackPreferences(audio: .hires, audioCeiling: .aac)
    XCTAssertEqual(try PlaybackSelector.select(manifest, preferences: downgraded).audio.id, aac.id)
    // A track the user picked by hand still wins over the downgrade.
    let manual = PlaybackPreferences(audio: .hires, audioCeiling: .aac, audioStreamID: dolby.id)
    XCTAssertEqual(try PlaybackSelector.select(manifest, preferences: manual).audio.id, dolby.id)
    // With the mode off, the user's own 首选音质 applies again.
    XCTAssertEqual(try PlaybackSelector.select(manifest,
      preferences: PlaybackPreferences(audio: .hires)).audio.id, hires.id)
  }

  func testExtraDataSavingStrategiesFollowTheToggle() {
    var settings = MacSettings()
    XCTAssertNil(LowDataPolicy.danmakuRefreshSeconds(settings))
    XCTAssertFalse(LowDataPolicy.skipCDNBenchmark(settings))
    XCTAssertNil(LowDataPolicy.liveQualityCeiling(settings))
    XCTAssertFalse(LowDataPolicy.skipLiveChat(settings))
    XCTAssertTrue(settings.set(.lowDataMode, .bool(true), capabilities: [.lowDataMode]))
    XCTAssertEqual(LowDataPolicy.danmakuRefreshSeconds(settings), 300)
    XCTAssertTrue(LowDataPolicy.skipCDNBenchmark(settings))
    XCTAssertEqual(LowDataPolicy.liveQualityCeiling(settings), 150)
    XCTAssertTrue(LowDataPolicy.skipLiveChat(settings))
    XCTAssertTrue(settings.set(.lowDataMode, .bool(false), capabilities: [.lowDataMode]))
    XCTAssertNil(LowDataPolicy.danmakuRefreshSeconds(settings))
    XCTAssertFalse(LowDataPolicy.skipCDNBenchmark(settings))
    XCTAssertNil(LowDataPolicy.liveQualityCeiling(settings))
    XCTAssertFalse(LowDataPolicy.skipLiveChat(settings))
  }

  func testSystemLowDataModeAutomaticallyEnablesEverySavingStrategy() {
    let settings = MacSettings()
    XCTAssertFalse(settings.bool(.lowDataMode))
    XCTAssertTrue(LowDataPolicy.enabled(settings, systemLowData: true))
    XCTAssertEqual(LowDataPolicy.qualityCeiling(settings, systemLowData: true), 64)
    XCTAssertEqual(LowDataPolicy.codecOrder(settings, systemLowData: true), [.av1, .hevc, .h264])
    XCTAssertEqual(LowDataPolicy.audioCeiling(settings, systemLowData: true), .aac)
    XCTAssertEqual(LowDataPolicy.danmakuRefreshSeconds(settings, systemLowData: true), 300)
    XCTAssertTrue(LowDataPolicy.skipCDNBenchmark(settings, systemLowData: true))
    XCTAssertEqual(LowDataPolicy.liveQualityCeiling(settings, systemLowData: true), 150)
    XCTAssertTrue(LowDataPolicy.skipLiveChat(settings, systemLowData: true))
    XCTAssertFalse(settings.bool(.lowDataMode), "system mode must not rewrite the manual preference")
    XCTAssertNil(LowDataPolicy.qualityCeiling(settings, systemLowData: false))
  }

  func testCoverAndAvatarGetSmallRenditions() throws {
    func small(_ string: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
      try XCTUnwrap(LowDataPolicy.smallImageURL(for: URL(string: string)!), file: file, line: line).absoluteString
    }
    XCTAssertEqual(try small("https://i0.hdslb.com/bfs/archive/abc.jpg"),
      "https://i0.hdslb.com/bfs/archive/abc.jpg@320w.webp")
    XCTAssertEqual(try small("http://i1.hdslb.com/bfs/album/abc.png"),
      "http://i1.hdslb.com/bfs/album/abc.png@320w.webp")
    XCTAssertEqual(try small("https://i0.hdslb.com/bfs/face/abc.jpg"),
      "https://i0.hdslb.com/bfs/face/abc.jpg@80w_80h.webp")
    XCTAssertEqual(try small("https://i0.hdslb.com/bfs/live/abc.jpg?q=1"),
      "https://i0.hdslb.com/bfs/live/abc.jpg@320w.webp?q=1")
  }

  func testOnlyBilibiliCoversAreResized() {
    let resized = LowDataPolicy.smallImageURL(for: URL(string: "https://i0.hdslb.com/bfs/archive/abc.jpg@400w_225h_1c.webp")!)!
    XCTAssertEqual(resized.absoluteString, "https://i0.hdslb.com/bfs/archive/abc.jpg@320w.webp")
    XCTAssertEqual(resized.absoluteString.components(separatedBy: "@").count, 2)
    for url in [
      "https://example.invalid/bfs/archive/a.jpg",
      "https://i0.hdslb.com.attacker.invalid/bfs/archive/a.jpg",
      "https://i0.hdslb.com/bfs/emote/doge.png",
      "https://i0.hdslb.com/bfs/subtitle/1.json",
      "https://i0.hdslb.com/bfs/videoshot/1.jpg",
      "https://i0.biliimg.com/bfs/wbi/a.png",
      "https://fixture.invalid/cover/1",
      "file:///tmp/bfs/archive/a.jpg",
    ] {
      XCTAssertNil(LowDataPolicy.smallImageURL(for: URL(string: url)!), url)
    }
  }
}
