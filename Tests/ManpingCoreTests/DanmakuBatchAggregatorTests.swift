import XCTest
@testable import ManpingCore

final class DanmakuBatchAggregatorTests: XCTestCase {
  func testElevenIdenticalLiveVotesBecomeOneDisplayLineWithoutChangingChatOrXML() throws {
    var aggregator = DanmakuBatchAggregator()
    var history = LiveChatHistory()
    let xml = "<i>" + (0..<11).map { index in
      "<d p=\"10,1,25,16777215,0,0,user\(index),\(index),0\">干杯</d>"
    }.joined() + "</i>"
    let parsed = try DanmakuParser.parse(Data(xml.utf8))
    for (index, message) in parsed.enumerated() {
      let live = LiveDanmaku(uid: Int64(index + 1), user: "用户\(index)", text: message.text,
        color: message.color, mode: Int64(message.mode))
      history.add(live, accountMid: nil)
      XCTAssertTrue(aggregator.ingest(live, at: 10))
    }

    XCTAssertEqual(history.lines.count, 11)
    XCTAssertEqual(parsed.map(\.text), Array(repeating: "干杯", count: 11))
    XCTAssertTrue(parsed.allSatisfy { $0.displayText == nil })
    XCTAssertTrue(aggregator.flush(at: 10.09).isEmpty)
    let output = aggregator.flush(at: 11)
    XCTAssertEqual(output.count, 1)
    XCTAssertEqual(output.first?.text, "干杯")
    XCTAssertEqual(output.first?.displayText, "干杯 ×11")
    XCTAssertEqual(output.first?.time, 11)
    XCTAssertTrue(aggregator.flush(at: 11.1).isEmpty, "a published group must not be emitted again")
  }

  func testWindowIsMediaClockBasedAndCommentsAtTheBoundaryStartANewGroup() {
    var aggregator = DanmakuBatchAggregator()
    for time in [5.0, 5.5, 5.999] {
      aggregator.ingest(DanmakuComment(time: time, text: "干杯"), at: time)
    }
    aggregator.ingest(DanmakuComment(time: 6, text: "干杯"), at: 6)

    let first = aggregator.flush(at: 6)
    XCTAssertEqual(first.map(\.displayText), ["干杯 ×3"])
    XCTAssertEqual(first.map(\.time), [6])
    XCTAssertEqual(aggregator.pendingCount, 1)
    let second = aggregator.flush(at: 7)
    XCTAssertEqual(second.map(\.displayText), [nil], "a single line keeps its original text")
    XCTAssertEqual(second.map(\.text), ["干杯"])
  }

  func testPauseDoesNotAdvanceTheWindowAcrossWallClockFlushes() {
    var aggregator = DanmakuBatchAggregator()
    aggregator.ingest(DanmakuComment(time: 20, text: "暂停也计数"), at: 20)
    for _ in 0..<100 { XCTAssertTrue(aggregator.flush(at: 20).isEmpty) }
    XCTAssertTrue(aggregator.flush(at: 20.999).isEmpty)
    let output = aggregator.flush(at: 21)
    XCTAssertEqual(output.count, 1)
    XCTAssertEqual(output.first?.displayText, nil)
  }

  func testExactTextColorAndModeKeysKeepDifferentGroupsSeparate() {
    var aggregator = DanmakuBatchAggregator()
    let comments = [
      DanmakuComment(time: 0, color: 0xffffff, text: "干杯"),
      DanmakuComment(time: 0.1, color: 0xffffff, text: "干杯"),
      DanmakuComment(time: 0.2, color: 0xff0000, text: "干杯"),
      DanmakuComment(time: 0.3, color: 0xff0000, text: "干杯"),
      DanmakuComment(time: 0.4, color: 0xffffff, text: "干杯 "),
      DanmakuComment(time: 0.5, color: 0xffffff, text: "干杯 "),
    ]
    for (index, comment) in comments.enumerated() {
      XCTAssertTrue(aggregator.ingest(comment, at: comment.time), "ingest \(index)")
      XCTAssertEqual(aggregator.pendingCount, [1, 1, 2, 2, 3, 3][index], "groups after \(index)")
    }
    let output = aggregator.flush(at: 1.4)
    XCTAssertEqual(output.map(\.displayText), ["干杯 ×2", "干杯 ×2", "干杯  ×2"])
    XCTAssertEqual(output.map(\.color), [0xffffff, 0xff0000, 0xffffff])
  }

  func testSpecialModesEmotesRepliesAndUnknownTypesPassThrough() {
    var aggregator = DanmakuBatchAggregator()
    let messages = [
      LiveDanmaku(user: "a", text: "顶部", mode: 5),
      LiveDanmaku(user: "b", text: "底部", mode: 4),
      LiveDanmaku(user: "c", text: "高级", mode: 7),
      LiveDanmaku(user: "d", text: "表情", emotes: .object(["1": .string("url")])),
      LiveDanmaku(user: "e", text: "房间表情", roomEmote: .object(["1": .string("url")])),
      LiveDanmaku(user: "f", text: "回复", reply: .object(["reply_mid": .integer(1)])),
      LiveDanmaku(user: "g", text: "特殊", dmType: 1),
      LiveDanmaku(user: "h", text: "专属表情", emoticonUnique: "emoticon-1"),
    ]
    for (index, message) in messages.enumerated() {
      XCTAssertTrue(aggregator.ingest(message, at: Double(index) / 10))
      XCTAssertTrue(aggregator.ingest(message, at: Double(index) / 10))
    }
    let output = aggregator.flush(at: 0.9)
    XCTAssertEqual(output.count, 16)
    XCTAssertTrue(output.allSatisfy { $0.displayText == nil })
    XCTAssertEqual(output.map(\.text), messages.flatMap { [$0.text, $0.text] })
    XCTAssertEqual(aggregator.pendingCount, 0)
  }

  func testDisabledAggregationKeepsEveryOriginalLine() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(enabled: false))
    for _ in 0..<11 { aggregator.ingest(LiveDanmaku(user: "u", text: "干杯"), at: 3) }
    let output = aggregator.flush(at: 3.1)
    XCTAssertEqual(output.count, 11)
    XCTAssertTrue(output.allSatisfy { $0.text == "干杯" && $0.displayText == nil })
  }

  func testGroupLimitSealsOldestAndStillMergesLateDuplicates() {
    var limitedGroups = DanmakuBatchAggregator(configuration: .init(maximumGroups: 2))
    limitedGroups.ingest(DanmakuComment(time: 0, text: "A"), at: 0)
    limitedGroups.ingest(DanmakuComment(time: 0, text: "A"), at: 0)
    limitedGroups.ingest(DanmakuComment(time: 0, text: "B"), at: 0)
    limitedGroups.ingest(DanmakuComment(time: 0, text: "C"), at: 0)
    limitedGroups.ingest(DanmakuComment(time: 0, text: "C"), at: 0)
    XCTAssertEqual(limitedGroups.pendingCount, 2)
    let output = limitedGroups.flush(at: 1)
    XCTAssertEqual(output.map(\.displayText), ["A ×2", nil, "C ×2"])
    XCTAssertEqual(output.map(\.text), ["A", "B", "C"])

    var limitedCount = DanmakuBatchAggregator(configuration: .init(maximumCount: 3))
    for _ in 0..<7 { limitedCount.ingest(DanmakuComment(time: 2, text: "投票"), at: 2) }
    XCTAssertEqual(limitedCount.flush(at: 2.1).map(\.displayText), ["投票 ×3", "投票 ×3"])
    XCTAssertEqual(limitedCount.pendingCount, 1)
    XCTAssertEqual(limitedCount.flush(at: 3.1).map(\.displayText), [nil])
  }

  func testBusyRoomDoesNotLeakRepeatedSpamAfterTheGroupLimit() {
    var aggregator = DanmakuBatchAggregator(
      configuration: .init(window: 5, maximumGroups: 64))
    for index in 0..<64 {
      aggregator.ingest(DanmakuComment(time: 10, text: "其他\(index)"), at: 10)
    }
    for _ in 0..<11 {
      aggregator.ingest(DanmakuComment(time: 10.1, text: "吃麻辣烫"), at: 10.1)
    }
    XCTAssertEqual(aggregator.pendingCount, 64)
    let output = aggregator.flush(at: 15.1)
    XCTAssertEqual(output.filter { $0.text == "吃麻辣烫" }.map(\.displayText), ["吃麻辣烫 ×11"])
  }

  func testSimilarTextsMergeIntoTheFirstGroupWithinTheWindow() {
    var aggregator = DanmakuBatchAggregator()
    for (index, text) in ["哈哈哈哈", "哈哈哈哈哈", "哈哈哈啊哈"].enumerated() {
      XCTAssertTrue(aggregator.ingest(DanmakuComment(time: Double(index) * 0.1, text: text),
        at: Double(index) * 0.1))
    }
    let output = aggregator.flush(at: 2)
    XCTAssertEqual(output.count, 1)
    XCTAssertEqual(output.first?.text, "哈哈哈哈", "the first text stays the group's source text")
    XCTAssertEqual(output.first?.displayText, "哈哈哈哈 ×3")
  }

  func testSimilarityThresholdSeparatesUnrelatedTextsAndHonoursExactMode() {
    var aggregator = DanmakuBatchAggregator()
    aggregator.ingest(DanmakuComment(time: 0, text: "干杯"), at: 0)
    aggregator.ingest(DanmakuComment(time: 0.1, text: "干杯干杯"), at: 0.1)
    aggregator.ingest(DanmakuComment(time: 0.2, text: "干杯"), at: 0.2)
    let output = aggregator.flush(at: 2)
    XCTAssertEqual(output.map(\.text), ["干杯", "干杯干杯"])
    XCTAssertEqual(output.map(\.displayText), ["干杯 ×2", nil])

    var exactOnly = DanmakuBatchAggregator(configuration: .init(similarity: 1))
    exactOnly.ingest(DanmakuComment(time: 0, text: "全员都要"), at: 0)
    exactOnly.ingest(DanmakuComment(time: 0.1, text: "全员都要啊"), at: 0.1)
    XCTAssertEqual(exactOnly.flush(at: 2).map(\.displayText), [nil, nil])

    var colored = DanmakuBatchAggregator()
    colored.ingest(DanmakuComment(time: 0, color: 0xffffff, text: "全员都要"), at: 0)
    colored.ingest(DanmakuComment(time: 0.1, color: 0xff0000, text: "全员都要啊"), at: 0.1)
    XCTAssertEqual(colored.flush(at: 2).map(\.displayText), [nil, nil],
      "similar texts of another colour must stay separate")
  }

  func testVodTrackMergesSimilarLinesAndKeepsTheFirstCommentTime() {
    let comments = [
      DanmakuComment(time: 10, text: "全员都要"),
      DanmakuComment(time: 10.2, text: "全员都要啊"),
      DanmakuComment(time: 10.4, text: "全员都要吧"),
      DanmakuComment(time: 12, text: "下一页"),
    ]
    let merged = DanmakuBatchAggregator.aggregate(comments, configuration: .init(window: 5))
    XCTAssertEqual(merged.map(\.text), ["全员都要", "下一页"])
    XCTAssertEqual(merged.map(\.displayText), ["全员都要 ×3", nil])
    XCTAssertEqual(merged.first?.time, 10)

    let exact = DanmakuBatchAggregator.aggregate(comments,
      configuration: .init(window: 5, similarity: 1))
    XCTAssertEqual(exact.count, 4)
  }

  func testTextSimilarityReportsThresholdBoundariesAndGraphemeCounts() {
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("干杯", "干杯", minimum: 1), 1)
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("全员都要", "全员都要啊", minimum: 0.8) ?? 0,
      0.8, accuracy: 1e-9, "four to five characters with one edit is exactly 80%")
    XCTAssertNil(DanmakuBatchAggregator.textSimilarity("全员都要", "全员都要啊", minimum: 0.81))
    XCTAssertNil(DanmakuBatchAggregator.textSimilarity("干杯", "干杯干杯", minimum: 0.8))
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("abc", "abd", minimum: 0.66) ?? 0,
      2.0 / 3.0, accuracy: 1e-9)
    XCTAssertNil(DanmakuBatchAggregator.textSimilarity("", "干杯", minimum: 0.5))
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("", "", minimum: 0.5) ?? 0, 1)
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("😀加油啊吧", "😀加油啊哈", minimum: 0.8) ?? 0,
      0.8, accuracy: 1e-9, "emoji count as one character, not several scalars")
    XCTAssertEqual(DanmakuBatchAggregator.textSimilarity("abc", "abd", minimum: 0.5),
      DanmakuBatchAggregator.textSimilarity("abd", "abc", minimum: 0.5))
  }

  func testSimilarTextPicksTheMostSimilarGroupInsteadOfTheOldest() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(similarity: 0.5))
    aggregator.ingest(DanmakuComment(time: 0, text: "aabbbb"), at: 0)
    aggregator.ingest(DanmakuComment(time: 0.1, text: "aaaaaa"), at: 0.1)
    XCTAssertEqual(aggregator.pendingCount, 2, "the two groups are below the threshold to each other")
    aggregator.ingest(DanmakuComment(time: 0.2, text: "aaaaab"), at: 0.2)
    let output = aggregator.flush(at: 2)
    XCTAssertEqual(output.map(\.text), ["aabbbb", "aaaaaa"])
    XCTAssertEqual(output.map(\.displayText), [nil, "aaaaaa ×2"],
      "the newer group at 5/6 similarity wins over the older group at 1/2")
  }

  func testSimilarMergingRespectsTheCountLimitAndSealsBeforeStartingAnotherGroup() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(similarity: 0.8, maximumCount: 3))
    for (index, text) in ["全员都要", "全员都要啊", "全员都要吧"].enumerated() {
      XCTAssertTrue(aggregator.ingest(DanmakuComment(time: Double(index) * 0.1, text: text),
        at: Double(index) * 0.1))
    }
    XCTAssertEqual(aggregator.pendingCount, 0, "reaching the count limit seals the similar group")
    XCTAssertTrue(aggregator.ingest(DanmakuComment(time: 0.3, text: "全员都要哟"), at: 0.3))
    XCTAssertEqual(aggregator.pendingCount, 1)
    let output = aggregator.flush(at: 2)
    XCTAssertEqual(output.map(\.text), ["全员都要", "全员都要哟"])
    XCTAssertEqual(output.map(\.displayText), ["全员都要 ×3", nil])
  }

  func testSimilarMergingRespectsTheGroupLimitAndWindowBoundary() {
    var limited = DanmakuBatchAggregator(configuration: .init(maximumGroups: 1))
    limited.ingest(DanmakuComment(time: 0, text: "哈哈哈哈"), at: 0)
    limited.ingest(DanmakuComment(time: 0.1, text: "干杯干杯"), at: 0.1)
    limited.ingest(DanmakuComment(time: 0.2, text: "干杯干杯啊"), at: 0.2)
    let output = limited.flush(at: 2)
    XCTAssertEqual(output.map(\.text), ["哈哈哈哈", "干杯干杯"])
    XCTAssertEqual(output.map(\.displayText), [nil, "干杯干杯 ×2"])

    var windowed = DanmakuBatchAggregator(configuration: .init(window: 1))
    windowed.ingest(DanmakuComment(time: 10, text: "全员都要"), at: 10)
    windowed.ingest(DanmakuComment(time: 10.5, text: "全员都要啊"), at: 10.5)
    XCTAssertTrue(windowed.flush(at: 10.999).isEmpty)
    XCTAssertEqual(windowed.flush(at: 11).map(\.displayText), ["全员都要 ×2"])
    windowed.ingest(DanmakuComment(time: 11, text: "全员都要吧"), at: 11)
    XCTAssertEqual(windowed.flush(at: 12).map(\.text), ["全员都要吧"])
    XCTAssertTrue(windowed.flush(at: 12).isEmpty, "the closed window already emitted its line")
  }

  func testLiveSimilarVotesMergeWhileFixedModesAndEmotesPassThrough() {
    var aggregator = DanmakuBatchAggregator()
    for (index, text) in ["全员都要", "全员都要啊", "全员都要吧"].enumerated() {
      XCTAssertTrue(aggregator.ingest(LiveDanmaku(user: "u\(index)", text: text),
        at: Double(index) * 0.1))
    }
    XCTAssertTrue(aggregator.ingest(LiveDanmaku(user: "top", text: "全员都要", mode: 5), at: 0.4))
    XCTAssertTrue(aggregator.ingest(LiveDanmaku(user: "emote", text: "全员都要",
      emotes: .object(["1": .string("url")])), at: 0.5))
    let output = aggregator.flush(at: 2)
    XCTAssertEqual(output.count, 3)
    XCTAssertEqual(output.first { $0.mode == 1 }?.displayText, "全员都要 ×3")
    XCTAssertEqual(output.compactMap(\.displayText), ["全员都要 ×3"],
      "the fixed top comment and the emote message pass through unmerged")

    var exact = DanmakuBatchAggregator(configuration: .init(similarity: 1))
    for _ in 0..<2 { exact.ingest(DanmakuComment(time: 0, text: "干杯"), at: 0) }
    XCTAssertEqual(exact.flush(at: 2).map(\.displayText), ["干杯 ×2"],
      "identical text still merges at a 100% threshold")
  }

  func testSimilarityPreferenceLoadsDefaultsAndClampsStoredValues() {
    let defaults = MemoryPreferences()
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).similarity, 0.8)
    defaults.set(0.6, forKey: DanmakuBatchAggregator.Configuration.similarityKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).similarity, 0.6)
    defaults.set(5.0, forKey: DanmakuBatchAggregator.Configuration.similarityKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).similarity,
      DanmakuBatchAggregator.Configuration.maximumSimilarity)
    defaults.set(0.1, forKey: DanmakuBatchAggregator.Configuration.similarityKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).similarity,
      DanmakuBatchAggregator.Configuration.minimumSimilarity)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration(similarity: .nan).similarity, 0.8)
    XCTAssertNotEqual(DanmakuBatchAggregator.Configuration(similarity: 0.8),
      DanmakuBatchAggregator.Configuration(similarity: 0.9), "a threshold change must rebuild the aggregator")
  }

  func testConfigurationDefaultsAndStoredLimitsAreBounded() {
    let defaults = MemoryPreferences()
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults), .init())
    defaults.set(false, forKey: DanmakuBatchAggregator.Configuration.enabledKey)
    defaults.set(-10, forKey: DanmakuBatchAggregator.Configuration.maximumGroupsKey)
    defaults.set(Int.max, forKey: DanmakuBatchAggregator.Configuration.maximumCountKey)
    let loaded = DanmakuBatchAggregator.Configuration.load(from: defaults)
    XCTAssertFalse(loaded.enabled)
    XCTAssertEqual(loaded.maximumGroups, 1)
    XCTAssertEqual(loaded.maximumCount, DanmakuBatchAggregator.Configuration.maximumAllowedCount)
  }

  func testResetClearsPendingSealedAndDirectOutputsAndAllowsClockRestart() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(maximumCount: 2))
    aggregator.ingest(DanmakuComment(time: 50, text: "待合并"), at: 50)
    aggregator.ingest(DanmakuComment(time: 50, text: "已封口"), at: 50)
    aggregator.ingest(DanmakuComment(time: 50, text: "已封口"), at: 50)
    aggregator.ingest(DanmakuComment(time: 51, mode: 5, text: "直通"), at: 51)
    aggregator.reset()
    XCTAssertEqual(aggregator.pendingCount, 0)
    XCTAssertTrue(aggregator.flush(at: 0).isEmpty)
    XCTAssertTrue(aggregator.ingest(DanmakuComment(time: 0, text: "新流"), at: 0))
    XCTAssertEqual(aggregator.flush(at: 1).map(\.text), ["新流"])
  }

  func testOutputAndIngestRejectBackwardMediaTime() {
    var aggregator = DanmakuBatchAggregator()
    aggregator.ingest(DanmakuComment(time: 4, text: "现在"), at: 4)
    XCTAssertEqual(aggregator.flush(at: 5).map(\.time), [5])
    XCTAssertFalse(aggregator.ingest(DanmakuComment(time: 4.5, text: "陈旧"), at: 4.5))
    XCTAssertTrue(aggregator.flush(at: 4.5).isEmpty)
    aggregator.ingest(DanmakuComment(time: 5.1, mode: 5, text: "下一条"), at: 5.1)
    XCTAssertEqual(aggregator.flush(at: 5.2).map(\.time), [5.2])
  }

  func testFilteringAndAIMaterialUseOriginalTextWhileLaneWidthUsesDisplayText() throws {
    let comment = DanmakuComment(time: 0, text: "干杯", displayText: "干杯 ×11")
    XCTAssertTrue(DanmakuFilter(rules: ["/×11/"]).compiled().allows(comment))
    XCTAssertFalse(DanmakuFilter(rules: ["/^干杯$/"]).compiled().allows(comment))
    XCTAssertGreaterThan(DanmakuTimeline.estimatedLength(comment.displayedText),
      DanmakuTimeline.estimatedLength(comment.text))

    let short = DanmakuComment(time: 0, text: "干杯")
    let next = DanmakuComment(time: 0.9, text: "x")
    let original = DanmakuTimeline(comments: [short, next])
    let aggregated = DanmakuTimeline(comments: [comment, next])
    XCTAssertEqual(original.visible(at: 1.2).last?.lane, 0)
    XCTAssertEqual(aggregated.visible(at: 1.2).last?.lane, 1,
      "the count suffix must reserve a wider lane before placement")

    let originals = (0..<20).map { DanmakuComment(time: Double($0), text: "原文\($0)", displayText: "展示文本 ×11") }
    let digest = try XCTUnwrap(AIDanmakuDigest.make(originals, duration: 20))
    XCTAssertTrue(digest.allQuotes.allSatisfy { $0.text.hasPrefix("原文") && !$0.text.contains("×11") })
  }

  func testConfigurableWindowExpiresAtItsOwnBoundaryAndStartsAFreshCount() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(window: 2.5))
    for time in [10.0, 10.4, 10.8] {
      aggregator.ingest(DanmakuComment(time: time, text: "投票"), at: time)
    }
    XCTAssertTrue(aggregator.flush(at: 12.4).isEmpty)
    XCTAssertEqual(aggregator.pendingCount, 1)
    XCTAssertEqual(aggregator.flush(at: 12.5).map(\.displayText), ["投票 ×3"])
    XCTAssertEqual(aggregator.pendingCount, 0)

    for time in [12.5, 12.6] {
      aggregator.ingest(DanmakuComment(time: time, text: "投票"), at: time)
    }
    XCTAssertTrue(aggregator.flush(at: 14.9).isEmpty)
    XCTAssertEqual(aggregator.flush(at: 15).map(\.displayText), ["投票 ×2"])
  }

  func testConsecutiveWindowsNeverAccumulateIntoAWholeVideoTotal() {
    var aggregator = DanmakuBatchAggregator()
    for (time, count) in [(10.0, 3), (11.0, 2), (12.0, 1)] {
      for _ in 0..<count {
        aggregator.ingest(DanmakuComment(time: time, text: "刷屏"), at: time)
      }
    }
    let output = aggregator.flush(at: 12)
    XCTAssertEqual(output.map(\.displayText), ["刷屏 ×3", "刷屏 ×2"])
    XCTAssertEqual(aggregator.pendingCount, 1)
    XCTAssertEqual(aggregator.flush(at: 13).map(\.displayText), [nil])
  }

  func testCountKeepsUpdatingUntilTheWindowClosesEvenWhilePaused() {
    var aggregator = DanmakuBatchAggregator(configuration: .init(window: 2))
    for _ in 0..<3 { aggregator.ingest(DanmakuComment(time: 30, text: "同款"), at: 30) }
    for _ in 0..<50 { XCTAssertTrue(aggregator.flush(at: 30).isEmpty) }
    aggregator.ingest(DanmakuComment(time: 30.5, text: "同款"), at: 30.5)
    XCTAssertTrue(aggregator.flush(at: 31.9).isEmpty)
    XCTAssertEqual(aggregator.flush(at: 32).map(\.displayText), ["同款 ×4"])
  }

  func testVodTrackMergesRepeatedVotesWithinWindowAndKeepsFirstTimestamp() throws {
    let xml = "<i>" + (0..<11).map { index in
      "<d p=\"\(10 + Double(index) * 0.02),1,25,16777215,0,0,user\(index),\(index),0\">全员都要</d>"
    }.joined() + "</i>"
    let parsed = try DanmakuParser.parse(Data(xml.utf8))
    let merged = DanmakuBatchAggregator.aggregate(parsed, configuration: .init(window: 5))

    XCTAssertEqual(merged.count, 1)
    XCTAssertEqual(merged.first?.text, "全员都要", "original text stays for filter/density/AI")
    XCTAssertEqual(merged.first?.displayText, "全员都要 ×11")
    XCTAssertEqual(merged.first?.time, 10, "merged line keeps its first comment's video time")
  }

  func testVodTrackCountsEachWindowSeparatelyAndPassesFixedModesThrough() {
    let comments = (0..<3).flatMap { second -> [DanmakuComment] in
      (0..<4).map { DanmakuComment(time: Double(second) * 2 + Double($0) * 0.05, text: "投票") }
    } + [DanmakuComment(time: 4.5, mode: 5, text: "顶部"),
         DanmakuComment(time: 4.6, mode: 4, text: "底部")]
    let merged = DanmakuBatchAggregator.aggregate(comments, configuration: .init(window: 1))
    XCTAssertEqual(merged.filter { $0.text == "投票" }.map(\.displayText),
      ["投票 ×4", "投票 ×4", "投票 ×4"])
    XCTAssertTrue(merged.contains { $0.text == "顶部" && $0.displayText == nil })
    XCTAssertTrue(merged.contains { $0.text == "底部" && $0.displayText == nil })
    XCTAssertEqual(merged.last?.time, 4.6)
  }

  func testVodAggregationDisabledKeepsEveryOriginalLine() {
    let comments = (0..<11).map { DanmakuComment(time: Double($0) * 0.1, text: "全员都要") }
    let merged = DanmakuBatchAggregator.aggregate(comments, configuration: .init(enabled: false))
    XCTAssertEqual(merged.count, 11)
    XCTAssertTrue(merged.allSatisfy { $0.displayText == nil })
  }

  func testVodWindowBeyondFiveSecondsMergesAcrossFiftySeconds() {
    let comments = (0..<11).map { DanmakuComment(time: 10 + Double($0) * 5, text: "投票") }
    let wide = DanmakuBatchAggregator.aggregate(comments, configuration: .init(window: 60))
    XCTAssertEqual(wide.map(\.displayText), ["投票 ×11"])
    XCTAssertEqual(wide.first?.time, 10)

    let narrow = DanmakuBatchAggregator.aggregate(comments, configuration: .init(window: 5))
    XCTAssertEqual(narrow.count, 11, "a five-second window must not merge five-second-apart lines")
    XCTAssertTrue(narrow.allSatisfy { $0.displayText == nil })
  }

  func testRealLiveDanmakuWithEmptyJsonStringFieldsStillMerges() throws {
    // Real B站 DANMU_MSG carries meta[13] as the string "{}" and extra.emoticon_unique as "".
    // value("{}") decodes to .string("{}"), which must not be mistaken for a room emote.
    let extra: [String: Any] = ["mode": 0, "dm_type": 0, "content": "担心", "emoticon_unique": ""]
    var meta: [Any] = Array(repeating: 0, count: 15)
    meta[1] = 1
    meta[13] = "{}"
    meta.append(["extra": String(decoding: try JSONSerialization.data(withJSONObject: extra), as: UTF8.self)])
    let info: [Any] = [meta, "担心", [42, "观众"]]
    let events = LiveChatPacket.event(["cmd": "DANMU_MSG", "info": info])
    guard case .danmaku(let message) = try XCTUnwrap(events.first) else { return XCTFail() }

    var aggregator = DanmakuBatchAggregator()
    for _ in 0..<11 { XCTAssertTrue(aggregator.ingest(message, at: 10)) }
    XCTAssertEqual(aggregator.flush(at: 11).map(\.displayText), ["担心 ×11"])
  }

  func testWindowPreferenceLoadsBoundsAndRejectsInvalidValues() {
    let defaults = MemoryPreferences()
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).window, 1)
    defaults.set(2.5, forKey: DanmakuBatchAggregator.Configuration.windowKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).window, 2.5)
    defaults.set(30.0, forKey: DanmakuBatchAggregator.Configuration.windowKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).window, 30,
      "a manually entered window above five seconds must survive preference loading")
    defaults.set(100.0, forKey: DanmakuBatchAggregator.Configuration.windowKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).window,
      DanmakuBatchAggregator.Configuration.maximumWindow)
    defaults.set(-3.0, forKey: DanmakuBatchAggregator.Configuration.windowKey)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration.load(from: defaults).window,
      DanmakuBatchAggregator.Configuration.minimumWindow)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration(window: .nan).window, 1)
    XCTAssertEqual(DanmakuBatchAggregator.Configuration(window: .infinity).window, 1)
    XCTAssertNotEqual(DanmakuBatchAggregator.Configuration(window: 1),
      DanmakuBatchAggregator.Configuration(window: 2), "a window change must rebuild the aggregator")
  }
}
