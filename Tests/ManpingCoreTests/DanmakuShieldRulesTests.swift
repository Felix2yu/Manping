import XCTest
@testable import ManpingCore

/// The built-in rule list, its migration from the old `[String]` format, and the exclusivity of
/// the two shield sources. The behaviour these lock down is what the settings window and the
/// player panel both depend on.
final class DanmakuShieldRulesTests: XCTestCase {
  private func comment(_ text: String, hash: String? = nil) -> DanmakuComment {
    DanmakuComment(time: 1, text: text, userHash: hash)
  }

  // MARK: - 旧格式

  func testLegacyStringListMigratesIntoStructuredRules() throws {
    let json = Data("""
    {"rules":["剧透","/^哈+$/","/a(b/"],"hideScrolling":false,"hideTop":true,"hideBottom":false,
     "hideColored":false,"level":3}
    """.utf8)
    let filter = try JSONDecoder().decode(DanmakuFilter.self, from: json)
    XCTAssertEqual(filter.rules.map(\.kind), [.keyword, .pattern, .pattern])
    XCTAssertEqual(filter.rules.map(\.value), ["剧透", "^哈+$", "a(b"])
    XCTAssertTrue(filter.rules[0].enabled)
    XCTAssertTrue(filter.rules[1].enabled)
    XCTAssertFalse(filter.rules[2].enabled, "an invalid legacy pattern is kept but switched off")
    XCTAssertEqual(filter.source, .builtin, "old files predate the source choice")
    XCTAssertTrue(filter.hideTop)
    XCTAssertEqual(filter.level, 3)
    // The kept-but-disabled pattern neither matches nor degrades into a keyword.
    XCTAssertTrue(filter.compiled().allows(comment("/a(b/")))
    XCTAssertFalse(filter.compiled().allows(comment("哈哈哈")))
  }

  func testEncodingWritesADowngradeMirrorAnOlderBuildCanRead() throws {
    let filter = DanmakuFilter(rules: [
      DanmakuShieldRule(kind: .keyword, value: "剧透"),
      DanmakuShieldRule(kind: .pattern, value: "^哈+$"),
      DanmakuShieldRule(kind: .pattern, value: "关掉的", enabled: false),
      DanmakuShieldRule(kind: .userHash, value: "abcdef12"),
    ], level: 2)
    let data = try JSONEncoder().encode(filter)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(object["rules"] as? [String], ["剧透", "/^哈+$/"],
      "older builds read `rules` as strings; disabled and sender rules have no old spelling")
    XCTAssertEqual(object["source"] as? String, "builtin")
    XCTAssertNotNil(object["shieldRules"])
    // The same document read back keeps every entry, including the ones the mirror drops.
    XCTAssertEqual(try JSONDecoder().decode(DanmakuFilter.self, from: data).rules.count, 4)
  }

  func testDecodingWithoutSourceDefaultsToBuiltin() throws {
    let json = Data("""
    {"rules":[],"hideScrolling":false,"hideTop":false,"hideBottom":false,"hideColored":false,"level":0}
    """.utf8)
    XCTAssertEqual(try JSONDecoder().decode(DanmakuFilter.self, from: json).source, .builtin)
  }

  // MARK: - 来源互斥

  func testSourcesAreExclusive() {
    let account = DanmakuAccountShield(keywords: ["剧透"], patterns: ["^哈+$"], users: ["abcdef12"])
    var filter = DanmakuFilter(rules: [DanmakuShieldRule(kind: .keyword, value: "内置")])
    filter.account = account

    filter.source = .builtin
    var matcher = filter.compiled()
    XCTAssertFalse(matcher.allows(comment("内置规则命中")))
    XCTAssertTrue(matcher.allows(comment("前方剧透")), "built-in source ignores the account list")
    XCTAssertTrue(matcher.allows(comment("哈哈哈")))
    XCTAssertTrue(matcher.allows(comment("普通弹幕", hash: "abcdef12")))

    filter.source = .account
    matcher = filter.compiled()
    XCTAssertTrue(matcher.allows(comment("内置规则命中")), "account source ignores the built-in list")
    XCTAssertFalse(matcher.allows(comment("前方剧透")))
    XCTAssertFalse(matcher.allows(comment("哈哈哈")))
    XCTAssertFalse(matcher.allows(comment("普通弹幕", hash: "ABCDEF12")), "hash comparison ignores case")
  }

  func testTypeColourAndLevelSwitchesApplyToBothSources() {
    var filter = DanmakuFilter(hideTop: true, hideColored: true, level: 5)
    filter.account = DanmakuAccountShield(keywords: ["剧透"])
    for source in DanmakuShieldSource.allCases {
      filter.source = source
      let matcher = filter.compiled()
      XCTAssertFalse(matcher.allows(DanmakuComment(time: 1, mode: 5, text: "顶部")))
      XCTAssertFalse(matcher.allows(DanmakuComment(time: 1, color: 0xff0000, text: "彩色")))
      XCTAssertFalse(matcher.allows(DanmakuComment(time: 1, text: "低分", weight: 1)))
      XCTAssertTrue(matcher.allows(DanmakuComment(time: 1, text: "普通")))
    }
  }

  func testDisabledRulesDoNotMatch() {
    let matcher = DanmakuFilter(rules: [
      DanmakuShieldRule(kind: .keyword, value: "剧透", enabled: false),
      DanmakuShieldRule(kind: .pattern, value: "^哈+$", enabled: false),
      DanmakuShieldRule(kind: .userHash, value: "abcdef12", enabled: false),
    ]).compiled()
    XCTAssertTrue(matcher.allows(comment("前方剧透")))
    XCTAssertTrue(matcher.allows(comment("哈哈哈")))
    XCTAssertTrue(matcher.allows(comment("普通弹幕", hash: "abcdef12")))
  }

  func testSwitchingSourceThroughAnEditKeepsBothLists() {
    let stored = DanmakuFilter(rules: [DanmakuShieldRule(kind: .keyword, value: "内置")])
    let switched = stored.applying(.source(.account)).applying(.source(.builtin))
    XCTAssertEqual(switched.source, .builtin)
    XCTAssertEqual(switched.rules.map(\.value), ["内置"], "switching never edits either list")
  }

  // MARK: - 校验

  func testPatternKindStripsSlashesAndRejectsRunawayRegexes() {
    XCTAssertEqual(try? DanmakuShieldRule.validated(kind: .pattern, value: "/哈{3,}/").get().value, "哈{3,}")
    XCTAssertEqual(try? DanmakuShieldRule.validated(kind: .pattern, value: "哈{3,}").get().value, "哈{3,}")
    XCTAssertThrowsError(try DanmakuShieldRule.validated(kind: .pattern, value: "a(b").get())
    XCTAssertThrowsError(try DanmakuShieldRule.validated(kind: .pattern, value: "^(a+)+$").get())
    XCTAssertThrowsError(try DanmakuShieldRule.validated(kind: .keyword, value: "   ").get())
    XCTAssertEqual(try? DanmakuShieldRule.validated(kind: .userHash, value: " ABCDEF12 ").get().value, "abcdef12")
  }

  func testKeywordsSurviveAnyCharactersOfTheComment() {
    // The matcher buckets keywords by first character; matches must not depend on bucket order.
    let matcher = DanmakuFilter(rules: [
      DanmakuShieldRule(kind: .keyword, value: "高能"),
      DanmakuShieldRule(kind: .keyword, value: "awsl"),
      DanmakuShieldRule(kind: .keyword, value: "的配乐"),
    ]).compiled()
    XCTAssertFalse(matcher.allows(comment("前方高能预警")))
    XCTAssertFalse(matcher.allows(comment("AWSL!!")))
    XCTAssertFalse(matcher.allows(comment("这段的配乐真好")))
    XCTAssertTrue(matcher.allows(comment("这段转场真好")))
  }

  // MARK: - 官方列表解析

  func testParseKeepsWhatItCannotApply() throws {
    let shield = try DanmakuAccountShield.parse(["rule": [
      ["type": 0, "filter": "剧透"], ["type": 1, "filter": "^(a+)+$"],
      ["type": 1, "filter": "a(b"], ["type": 2, "filter": "ABCDEF12"],
      ["type": 7, "filter": "x"], ["type": 3, "filter": "y"],
      ["type": 0, "filter": "   "], ["type": 0, "filter": String(repeating: "长", count: 201)],
    ] as [[String: Any]]])
    XCTAssertEqual(shield.keywords, ["剧透"])
    XCTAssertEqual(shield.users, ["abcdef12"])
    XCTAssertEqual(shield.unsupportedTypes, [3, 7])
    XCTAssertEqual(shield.rejected.map(\.reason), ["正则过慢", "正则无效", "空规则", "超过字数上限"])
    XCTAssertEqual(shield.rejected.first?.value, "^(a+)+$", "the text is kept so it can be shown and fixed")
    XCTAssertEqual(shield.skipped, 2)
  }

  func testAccountShieldCacheFromAnOlderBuildStillDecodes() throws {
    let legacy = Data("""
    {"keywords":["剧透"],"patterns":[],"users":[],"skipped":0,"syncedAt":770000000,"enabled":true}
    """.utf8)
    let shield = try JSONDecoder().decode(DanmakuAccountShield.self, from: legacy)
    XCTAssertEqual(shield.keywords, ["剧透"])
    XCTAssertTrue(shield.rejected.isEmpty)
    XCTAssertTrue(shield.unsupportedTypes.isEmpty)
  }

  // MARK: - 导入

  func testImportMapsDedupesAndReportsOverflow() {
    let shield = DanmakuAccountShield(keywords: ["剧透", "剧透", "刷屏"], patterns: ["^哈+$"],
      users: ["ABCDEF12"], skipped: 1,
      rejected: [DanmakuAccountRejected(value: "^(a+)+$", reason: "正则过慢")])
    let existing = [DanmakuShieldRule(kind: .keyword, value: "剧透")]
    let plan = DanmakuShieldImport.plan(from: shield, existing: existing)
    XCTAssertEqual(plan.rules.map(\.value), ["刷屏", "^哈+$", "abcdef12", "^(a+)+$"])
    XCTAssertEqual(plan.rules.map(\.kind), [.keyword, .pattern, .userHash, .pattern])
    XCTAssertFalse(plan.rules[3].enabled, "a rule Bilibili sent but we cannot apply arrives switched off")
    XCTAssertEqual(plan.rules[3].note, "正则过慢")
    XCTAssertEqual(plan.alreadyPresent, 2, "the existing keyword, and the duplicate inside the account list")
    XCTAssertEqual(plan.overQuota, 0)
  }

  func testImportStopsAtThePerKindLimitAndSaysSo() {
    let shield = DanmakuAccountShield(
      keywords: (0..<(DanmakuShieldLimits.keywordCap + 5)).map { "k\($0)" },
      patterns: (0..<(DanmakuShieldLimits.patternCap + 1)).map { "p\($0)" })
    let plan = DanmakuShieldImport.plan(from: shield, existing: [])
    XCTAssertEqual(plan.rules.filter { $0.kind == .keyword }.count, DanmakuShieldLimits.keywordCap)
    XCTAssertEqual(plan.rules.filter { $0.kind == .pattern }.count, DanmakuShieldLimits.patternCap)
    XCTAssertEqual(plan.overQuota, 6, "nothing is dropped silently")
  }

  func testImportIntoAFullKindLeavesTheRestAlone() {
    let existing = (0..<DanmakuShieldLimits.keywordCap).map {
      DanmakuShieldRule(kind: .keyword, value: "k\($0)")
    }
    let plan = DanmakuShieldImport.plan(from: DanmakuAccountShield(keywords: ["新词"], patterns: ["^哈+$"]),
      existing: existing)
    XCTAssertEqual(plan.rules.map(\.value), ["^哈+$"], "a full keyword list must not block patterns")
    XCTAssertEqual(plan.overQuota, 1)
  }

  func testApplyingAnImportRespectsLimitsAndDuplicates() {
    let filter = DanmakuFilter(rules: [DanmakuShieldRule(kind: .keyword, value: "剧透")])
    let next = filter.applying(.importRules([
      DanmakuShieldRule(kind: .keyword, value: "剧透"),
      DanmakuShieldRule(kind: .keyword, value: "刷屏"),
      DanmakuShieldRule(kind: .pattern, value: "^哈+$"),
    ]))
    XCTAssertEqual(next.rules.map(\.value), ["剧透", "刷屏", "^哈+$"])
  }
}
