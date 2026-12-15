import XCTest
@testable import ManpingCore

final class SyncTests: XCTestCase {
  private let now: Int64 = 1_800_000_000_000

  private func setting(_ value: MacSettingValue, _ updatedAt: Int64) -> SyncSettingEntry {
    SyncSettingEntry(value: value, updatedAt: updatedAt)
  }

  private func document(revision: Int = 1, writer: String = "a",
    settings: [String: SyncSettingEntry] = [:],
    recommendationRules: [SyncEntry<RecommendationFilterRule>] = [],
    hiddenVideos: [SyncEntry<RecommendationHiddenVideo>] = [],
    danmakuSource: SyncEntry<DanmakuShieldSource> = SyncEntry(.builtin, updatedAt: 0),
    danmakuRules: [SyncEntry<DanmakuShieldRule>] = []) -> SyncDocument {
    SyncDocument(revision: revision, writtenAt: now, writer: writer, appVariant: "",
      settings: settings, recommendationRules: recommendationRules, hiddenVideos: hiddenVideos,
      danmakuSource: danmakuSource, danmakuRules: danmakuRules)
  }

  /// Ignores the bookkeeping fields so two merges can be compared on content alone.
  private func content(_ document: SyncDocument) -> SyncDocument {
    var copy = document.normalized()
    copy.revision = 0
    copy.writtenAt = 0
    copy.writer = ""
    return copy
  }

  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: - 键分类

  func testKeyPolicyPartitionsEverySetting() {
    let all = Set(MacSettingKey.allCases)
    let partitions = SyncKeyPolicy.syncedKeys
      .union(SyncKeyPolicy.machineLocalKeys)
      .union(SyncKeyPolicy.forbiddenKeys)
    XCTAssertEqual(partitions, all, "every setting must be classified")
    XCTAssertTrue(SyncKeyPolicy.syncedKeys.isDisjoint(with: SyncKeyPolicy.machineLocalKeys))
    XCTAssertTrue(SyncKeyPolicy.syncedKeys.isDisjoint(with: SyncKeyPolicy.forbiddenKeys))
    XCTAssertTrue(SyncKeyPolicy.machineLocalKeys.isDisjoint(with: SyncKeyPolicy.forbiddenKeys))
    XCTAssertEqual(SyncKeyPolicy.forbiddenKeys, [.historyServer])
  }

  func testMachineLocalKeysAreExactlyThePathControls() {
    let pathKeys = Set(MacSettingsCatalog.descriptors.filter { descriptor in
      switch descriptor.control {
      case .directory, .executable: return true
      default: return false
      }
    }.map(\.key))
    XCTAssertEqual(SyncKeyPolicy.machineLocalKeys, pathKeys)
  }

  /// Pins the catalog size so a new setting cannot start syncing without a decision.
  func testCatalogSizeIsPinned() {
    XCTAssertEqual(Set(MacSettingKey.allCases).count, 100,
      "新增设置键后，先决定它属于 synced / machineLocal / forbidden，再更新这个数字")
  }

  // MARK: - 文档

  func testDocumentRoundTripsWithStructuredShieldRules() throws {
    let rule = DanmakuShieldRule(kind: .pattern, value: "哈{3,}")
    let original = document(settings: ["appTheme": setting(.text("深色"), 5)],
      danmakuSource: SyncEntry(.account, updatedAt: 7), danmakuRules: [SyncEntry(rule, updatedAt: 9)])
    let decoded = try SyncDocument.decode(original.encoded())
    XCTAssertEqual(decoded, original)
    XCTAssertEqual(decoded.danmakuRules.first?.payload.kind, .pattern)
    XCTAssertEqual(decoded.danmakuSource.payload, .account)
  }

  func testNewerSchemaIsReadableAsAnErrorNotAsGarbage() {
    let data = Data(#"{"schemaVersion":2,"revision":9}"#.utf8)
    XCTAssertThrowsError(try SyncDocument.decode(data)) { error in
      XCTAssertEqual(error as? SyncDocumentError, .schemaTooNew(2))
    }
  }

  func testUnknownFieldsAreIgnored() throws {
    let json = """
    {"schemaVersion":1,"revision":3,"writtenAt":1,"writer":"a","appVariant":"",
     "settings":{},"recommendationRules":[],"hiddenVideos":[],
     "danmakuSource":{"payload":"builtin","updatedAt":0,"deleted":false},
     "danmakuFlags":{"hideScrolling":{"value":false,"updatedAt":0},"hideTop":{"value":false,"updatedAt":0},
       "hideBottom":{"value":false,"updatedAt":0},"hideColored":{"value":false,"updatedAt":0},
       "level":{"value":0,"updatedAt":0}},
     "danmakuRules":[],"futureSection":{"anything":true}}
    """
    let decoded = try SyncDocument.decode(Data(json.utf8))
    XCTAssertEqual(decoded.revision, 3)
  }

  // MARK: - 合并

  func testHigherTimestampWinsPerKey() {
    let left = document(settings: ["appTheme": setting(.text("深色"), 10)])
    let right = document(settings: ["appTheme": setting(.text("浅色"), 20)])
    let merged = SyncMerge.merge(local: left, remote: right, now: now).document
    XCTAssertEqual(merged.settings["appTheme"]?.value, .text("浅色"))
    XCTAssertTrue(SyncMerge.merge(local: right, remote: left, now: now)
      .document.settings["appTheme"]?.value == .text("浅色"))
  }

  func testDefaultTimestampLosesToARealChoice() {
    let left = document(settings: ["appTheme": setting(.text("深色"), 0)])
    let right = document(settings: ["appTheme": setting(.text("浅色"), 1)])
    XCTAssertEqual(SyncMerge.merge(local: left, remote: right, now: now)
      .document.settings["appTheme"]?.value, .text("浅色"))
  }

  func testEqualTimestampsResolveTheSameWayOnBothDevices() {
    let left = document(settings: ["appTheme": setting(.text("深色"), 5)])
    let right = document(settings: ["appTheme": setting(.text("浅色"), 5)])
    let forward = SyncMerge.merge(local: left, remote: right, now: now)
    let backward = SyncMerge.merge(local: right, remote: left, now: now)
    XCTAssertEqual(content(forward.document), content(backward.document))
    XCTAssertEqual(forward.conflicts.count, 1)
    XCTAssertEqual(forward.conflicts.first?.section, .settings)
  }

  func testTombstoneStopsADeletedRuleFromComingBack() {
    let rule = RecommendationFilterRule(kind: .author, valueID: 42, name: "某 UP 主")
    let alive = document(recommendationRules: [SyncEntry(rule, updatedAt: now - 2_000)])
    let deleted = document(recommendationRules: [SyncEntry(rule, updatedAt: now - 1_000, deleted: true)])
    let merged = SyncMerge.merge(local: alive, remote: deleted, now: now).document
    XCTAssertEqual(merged.recommendationRules.count, 1)
    XCTAssertTrue(merged.recommendationRules[0].deleted)
    XCTAssertTrue(merged.activeRecommendationRules.isEmpty)
    // Merging again with the stale copy must not resurrect it.
    XCTAssertTrue(SyncMerge.merge(local: merged, remote: alive, now: now)
      .document.activeRecommendationRules.isEmpty)
  }

  func testDeletionWinsWhenTimestampsAreEqual() {
    let rule = RecommendationFilterRule(kind: .author, valueID: 42, name: "某 UP 主")
    let alive = document(recommendationRules: [SyncEntry(rule, updatedAt: now - 1_000)])
    let deleted = document(recommendationRules: [SyncEntry(rule, updatedAt: now - 1_000, deleted: true)])
    for merged in [SyncMerge.merge(local: alive, remote: deleted, now: now).document,
                   SyncMerge.merge(local: deleted, remote: alive, now: now).document] {
      XCTAssertTrue(merged.activeRecommendationRules.isEmpty)
    }
  }

  /// Two Macs that made "the same" rule minted different UUIDs; merging on UUIDs would duplicate it.
  func testRulesAreMergedByBusinessIdentityNotUUID() {
    let mine = RecommendationFilterRule(kind: .subpartition, valueID: 100, name: "某个分区")
    let theirs = RecommendationFilterRule(kind: .subpartition, valueID: 100, name: "某个分区")
    XCTAssertNotEqual(mine.id, theirs.id)
    let merged = SyncMerge.merge(
      local: document(recommendationRules: [SyncEntry(mine, updatedAt: 10)]),
      remote: document(recommendationRules: [SyncEntry(theirs, updatedAt: 20)]), now: now).document
    XCTAssertEqual(merged.recommendationRules.count, 1)
    XCTAssertEqual(merged.activeRecommendationRules.first?.id, theirs.id)
  }

  func testMergeIsIdempotentAndCommutative() {
    let left = document(revision: 1,
      settings: ["appTheme": setting(.text("深色"), now - 5_000), "level": setting(.number(3), now - 5_000)],
      recommendationRules: [SyncEntry(RecommendationFilterRule(kind: .author, valueID: 1, name: "A"), updatedAt: now - 5_000)],
      hiddenVideos: [SyncEntry(RecommendationHiddenVideo(bvid: "BV1", aid: nil, title: "T"), updatedAt: now - 5_000)],
      danmakuRules: [SyncEntry(DanmakuShieldRule(kind: .keyword, value: "剧透"), updatedAt: now - 5_000)])
    let right = document(revision: 4,
      settings: ["appTheme": setting(.text("浅色"), now - 1_000), "level": setting(.number(5), now - 1_000)],
      recommendationRules: [SyncEntry(RecommendationFilterRule(kind: .author, valueID: 1, name: "A"), updatedAt: now - 1_000, deleted: true),
        SyncEntry(RecommendationFilterRule(kind: .author, valueID: 2, name: "B"), updatedAt: now - 1_000)],
      danmakuRules: [SyncEntry(DanmakuShieldRule(kind: .keyword, value: "刷屏"), updatedAt: now - 1_000)])

    let once = SyncMerge.merge(local: left, remote: right, now: now).document
    let twice = SyncMerge.merge(local: once, remote: right, now: now).document
    XCTAssertEqual(content(once), content(twice))
    XCTAssertEqual(content(SyncMerge.merge(local: right, remote: left, now: now).document), content(once))

    XCTAssertEqual(once.settings["appTheme"]?.value, .text("浅色"))
    XCTAssertEqual(once.settings["level"]?.value, .number(5))
    XCTAssertEqual(once.activeRecommendationRules.map(\.valueID), [2])
    XCTAssertEqual(once.activeDanmakuRules.map(\.value), ["剧透", "刷屏"], "union keeps both additions")
  }

  func testOldTombstonesArePruned() {
    let rule = RecommendationFilterRule(kind: .author, valueID: 9, name: "旧")
    let ancient = now - Int64(SyncDocument.tombstoneLifetime * 1000) - 1
    let merged = SyncMerge.merge(local: document(recommendationRules: [SyncEntry(rule, updatedAt: ancient, deleted: true)]),
      remote: document(), now: now).document
    XCTAssertTrue(merged.recommendationRules.isEmpty, "a tombstone past its lifetime is neither useful nor kept")
  }

  func testShieldSourceSwitchesWholesaleAndKeepsBothRuleLists() {
    let left = document(danmakuSource: SyncEntry(.builtin, updatedAt: 10),
      danmakuRules: [SyncEntry(DanmakuShieldRule(kind: .keyword, value: "内置"), updatedAt: 10)])
    let right = document(danmakuSource: SyncEntry(.account, updatedAt: 20))
    let merged = SyncMerge.merge(local: left, remote: right, now: now).document
    XCTAssertEqual(merged.danmakuSource.payload, .account, "the newer choice wins for the whole source")
    XCTAssertEqual(merged.activeDanmakuRules.map(\.value), ["内置"], "switching never deletes either list")
  }

  // MARK: - 快照

  func testUntouchedDefaultsAreStampedZeroAndChangesGetTheTick() {
    var settings = MacSettings.load(from: MemoryPreferences())
    XCTAssertTrue(settings.set(.volume, .number(42), capabilities: Set(MacSettingKey.allCases)))
    let local = SyncSnapshot.capture(settings: settings, recommendation: RecommendationFilter(),
      danmaku: DanmakuFilter())
    let document = SyncSnapshot.document(from: local, baseline: nil, tick: 500, writer: "a", appVariant: "")
    XCTAssertEqual(document.settings[MacSettingKey.volume.rawValue]?.updatedAt, 500)
    XCTAssertEqual(document.settings[MacSettingKey.theme.rawValue]?.updatedAt, 0,
      "a value nobody chose must not outrank another Mac")
  }

  func testRemoveBecomesATombstoneAndReAddingStopsIt() {
    let rule = RecommendationFilterRule(kind: .author, valueID: 3, name: "C")
    var filter = RecommendationFilter()
    _ = filter.add(rule)
    let local = SyncSnapshot.capture(settings: MacSettings.load(from: MemoryPreferences()),
      recommendation: filter, danmaku: DanmakuFilter())
    let published = SyncSnapshot.document(from: local, baseline: nil, tick: 100, writer: "a", appVariant: "")
    XCTAssertEqual(published.activeRecommendationRules.count, 1)

    let emptied = SyncSnapshot.capture(settings: MacSettings.load(from: MemoryPreferences()),
      recommendation: RecommendationFilter(), danmaku: DanmakuFilter())
    let after = SyncSnapshot.document(from: emptied, baseline: published, tick: 200, writer: "a", appVariant: "")
    XCTAssertEqual(after.recommendationRules.count, 1)
    XCTAssertTrue(after.recommendationRules[0].deleted)
    XCTAssertEqual(after.recommendationRules[0].updatedAt, 200)
  }

  func testPlanIsEmptyWhenTheDocumentMatchesLocal() {
    var settings = MacSettings.load(from: MemoryPreferences())
    _ = settings.set(.volume, .number(30), capabilities: Set(MacSettingKey.allCases))
    let local = SyncSnapshot.capture(settings: settings, recommendation: RecommendationFilter(),
      danmaku: DanmakuFilter())
    let document = SyncSnapshot.document(from: local, baseline: nil, tick: 10, writer: "a", appVariant: "")
    XCTAssertTrue(SyncSnapshot.plan(applying: document, to: local).isEmpty)
  }

  // MARK: - 传输

  func testWriteIsPrivateAndGuardedByTheDigest() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(SyncWorkspace.fileName)
    let first = try document(settings: ["appTheme": setting(.text("深色"), 1)]).encoded()
    try SyncTransport.write(first, to: file, expecting: nil)

    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

    let loaded = try XCTUnwrap(try SyncTransport.read(at: file))
    XCTAssertEqual(loaded.document.revision, 1)

    // A stale expectation must not overwrite what is there now.
    XCTAssertThrowsError(try SyncTransport.write(first, to: file, expecting: "stale")) { error in
      XCTAssertEqual(error as? SyncError, .concurrentWrite)
    }
  }

  func testReadOfAMissingFileIsNotAnError() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertNil(try SyncTransport.read(at: folder.appendingPathComponent(SyncWorkspace.fileName)))
  }

  func testPublishBumpsRevisionAndKeepsBothSides() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let publisher = SyncPublisher(fileURL: folder.appendingPathComponent(SyncWorkspace.fileName))

    let first = try publisher.publish(
      document(revision: 0, settings: ["appTheme": setting(.text("深色"), 10)]), now: 100)
    XCTAssertEqual(first.document.revision, 1)
    XCTAssertFalse(first.hadRemote)

    let second = try publisher.publish(
      document(revision: 0, settings: ["level": setting(.number(4), 20)]), now: 200)
    XCTAssertTrue(second.hadRemote)
    XCTAssertEqual(second.document.revision, 2)
    XCTAssertEqual(second.document.settings.count, 2, "the other key is carried through, not dropped")
  }

  func testPublishWithoutNewContentLeavesTheFileAlone() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(SyncWorkspace.fileName)
    let publisher = SyncPublisher(fileURL: file)

    let first = try publisher.publish(
      document(settings: ["appTheme": setting(.text("深色"), 10)]), now: 100)
    let before = try Data(contentsOf: file)

    // Same payload, as another device sees it after pulling: no new revision, no new bytes.
    let second = try publisher.publish(
      document(revision: 0, writer: "b", settings: ["appTheme": setting(.text("深色"), 10)]),
      now: 200)
    XCTAssertTrue(second.hadRemote)
    XCTAssertEqual(second.document, first.document)
    XCTAssertEqual(try Data(contentsOf: file), before)

    // A real change still writes.
    let third = try publisher.publish(
      document(revision: 0, writer: "b", settings: ["appTheme": setting(.text("浅色"), 300)]),
      now: 300)
    XCTAssertEqual(third.document.revision, first.document.revision + 1)
    XCTAssertEqual(third.document.settings["appTheme"]?.value, .text("浅色"))
  }

  func testReplaceIgnoresWhatIsAlreadyThere() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let publisher = SyncPublisher(fileURL: folder.appendingPathComponent(SyncWorkspace.fileName))
    _ = try publisher.publish(document(settings: ["appTheme": setting(.text("深色"), 10)]), now: 100)
    let replaced = try publisher.replace(with: document(settings: ["level": setting(.number(9), 300)]), now: 300)
    XCTAssertEqual(replaced.document.settings.keys.sorted(), ["level"])
  }

  func testVariantMismatchIsRefused() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let publisher = SyncPublisher(fileURL: folder.appendingPathComponent(SyncWorkspace.fileName))
    var debug = document()
    debug.appVariant = "-debug"
    _ = try publisher.publish(debug, now: 100)
    XCTAssertThrowsError(try publisher.publish(document(), now: 200)) { error in
      XCTAssertEqual(error as? SyncError, .variantMismatch)
    }
  }
}
