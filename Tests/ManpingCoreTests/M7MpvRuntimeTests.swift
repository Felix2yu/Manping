import Foundation
import XCTest
@testable import ManpingCore

final class M7MpvRuntimeTests: XCTestCase {
  func testSmoothMotionOnlyOptsIntoDisplaySyncWhenEnabled() {
    var settings = MacSettings()
    func properties() -> [String: String] { Dictionary(uniqueKeysWithValues: MpvRuntimePlan.properties(settings)) }
    XCTAssertEqual(properties()["video-sync"], "audio")
    XCTAssertEqual(properties()["interpolation"], "no")
    settings.set(.videoSmoothMotion, .bool(true), capabilities: [.videoSmoothMotion])
    XCTAssertEqual(properties()["video-sync"], "display-resample")
    XCTAssertEqual(properties()["interpolation"], "yes")
    XCTAssertEqual(properties()["tscale"], "oversample")
  }
  func testIPCEncodesURLAsDataAndRejectsInvalidCommands() throws {
    let url = "https://example.invalid/video?text=\"a\"&x=1\nsecond"
    let data = try MpvRuntimePlan.ipcData(command: ["loadfile", url], requestID: 9)
    XCTAssertEqual(data.last, 10)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(object["command"] as? [String], ["loadfile", url])
    XCTAssertEqual(object["request_id"] as? Int, 9)
    XCTAssertThrowsError(try MpvRuntimePlan.ipcData(command: [], requestID: 1))
    XCTAssertThrowsError(try MpvRuntimePlan.ipcData(command: ["bad\0"], requestID: 1))
  }
  func testSeekModesRejectNonfinitePositions() {
    XCTAssertNil(MpvRuntimePlan.seek(.infinity, precise: true))
    XCTAssertEqual(MpvRuntimePlan.seek(-1, precise: false), ["seek", "0.0", "absolute+keyframes"])
    XCTAssertEqual(MpvRuntimePlan.seek(12, precise: true), ["seek", "12.0", "absolute+exact"])
  }
  func testDanmakuSpeedChangesTravelTimeWithoutMovingPublicationTime() {
    let timeline = DanmakuTimeline(comments: [DanmakuComment(time: 10, text: "fixture")])
    XCTAssertTrue(timeline.visible(at: 9, speed: 2).isEmpty)
    XCTAssertEqual(timeline.visible(at: 12, speed: 1).first?.progress, 0.25)
    XCTAssertEqual(timeline.visible(at: 12, speed: 2).first?.progress, 0.5)
    XCTAssertTrue(timeline.visible(at: 15, speed: 2).isEmpty)
    XCTAssertEqual(timeline.visible(at: 15, speed: 0.5).count, 1)
  }
  func testCacheAndCoreAudioOptionsUseIndependentSettings() {
    var settings = MacSettings()
    let capabilities = Set(MacSettingKey.allCases)
    settings.set(.diskCache, .bool(true), capabilities: capabilities)
    settings.set(.diskCacheDirectory, .text("/tmp/mpv-cache-fixture"), capabilities: capabilities)
    settings.set(.audioExclusive, .bool(true), capabilities: capabilities)
    let properties = Dictionary(uniqueKeysWithValues: MpvRuntimePlan.properties(settings))
    XCTAssertEqual(properties["cache-on-disk"], "yes")
    XCTAssertEqual(properties["demuxer-cache-dir"], "/tmp/mpv-cache-fixture")
    XCTAssertEqual(properties["audio-exclusive"], "yes")
  }
  func testVolumeNormalizationSelectsFilterChainAndFallsBackToLiveCompression() {
    var settings = MacSettings()
    func properties(live: Bool = false) -> [String: String] {
      Dictionary(uniqueKeysWithValues: MpvRuntimePlan.properties(settings, live: live))
    }
    let capabilities: Set<MacSettingKey> = [.volumeNormalization]
    XCTAssertEqual(properties()["af"], "")
    XCTAssertNil(MpvRuntimePlan.audioFilter(settings))
    XCTAssertTrue(settings.set(.volumeNormalization, .text("loudness"), capabilities: capabilities))
    XCTAssertEqual(properties()["af"], "loudnorm=I=-16:TP=-1.5:LRA=11")
    XCTAssertEqual(properties(live: true)["af"], "dynaudnorm=f=250:g=15")
    XCTAssertTrue(settings.set(.volumeNormalization, .text("dynamic"), capabilities: capabilities))
    XCTAssertEqual(properties()["af"], "dynaudnorm=f=250:g=15")
    XCTAssertEqual(properties(live: true)["af"], "dynaudnorm=f=250:g=15")
    XCTAssertFalse(settings.set(.volumeNormalization, .text("aggressive"), capabilities: capabilities))
    XCTAssertEqual(settings.text(.volumeNormalization), "dynamic")
  }
  func testSubtitleDelayNormalizesToTenthsAndRejectsNonfiniteValues() {
    XCTAssertEqual(MpvRuntimePlan.subtitleDelay(0.26), 0.3)
    XCTAssertEqual(MpvRuntimePlan.subtitleDelay(-1.24), -1.2)
    XCTAssertEqual(MpvRuntimePlan.subtitleDelay(99), 10)
    XCTAssertEqual(MpvRuntimePlan.subtitleDelay(-99), -10)
    XCTAssertEqual(MpvRuntimePlan.subtitleDelay(0.01), 0)
    XCTAssertNil(MpvRuntimePlan.subtitleDelay(.nan))
    XCTAssertNil(MpvRuntimePlan.subtitleDelay(.infinity))
  }
  func testIPCObservedPropertiesCoverExternalSyncFields() {
    let observed = MpvRuntimePlan.ipcObservedProperties
    XCTAssertEqual(Set(observed).count, observed.count)
    for name in ["time-pos", "duration", "pause", "speed", "volume", "chapter-list",
      "sub-delay", "aid", "sid", "af", "glsl-shaders"] {
      XCTAssertTrue(observed.contains(name), "missing \(name)")
    }
  }
}
