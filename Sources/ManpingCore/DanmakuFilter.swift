import Foundation
import os

/// User danmaku shield: keywords, `/regex/` rules, comment types and the smart-shield level.
/// Applied while lanes are laid out, so a changed rule set takes effect on the running video
/// and every live line that arrives afterwards.
///
/// Exactly one rule source applies at a time — the user's own list (`.builtin`) or the list
/// synced from the signed-in account (`.account`). The two are never merged, so switching sides
/// is a complete replacement rather than an addition. The comment-type, colour and smart-level
/// switches are independent of the source and always apply.
public struct DanmakuFilter: Equatable, Sendable, Codable {
  /// The user's own rules. Only consulted while `source == .builtin`.
  public var rules: [DanmakuShieldRule]
  public var hideScrolling: Bool
  public var hideTop: Bool
  public var hideBottom: Bool
  /// Hides every comment that is not plain white.
  public var hideColored: Bool
  /// Bilibili smart-shield level 0–10: comments whose server weight is below it are hidden.
  /// 0 turns the shield off; comments without a weight are never hidden by it.
  public var level: Int
  /// Which list decides what is hidden. See `DanmakuShieldSource`.
  public var source: DanmakuShieldSource
  /// Shield words synced from the signed-in account (read-only); nil when none. Never persisted
  /// by `DanmakuFilterStore`, which always clears it before writing.
  public var account: DanmakuAccountShield?

  public static let maximumValueLength = DanmakuShieldLimits.maximumValueLength

  public init(rules: [DanmakuShieldRule] = [], hideScrolling: Bool = false, hideTop: Bool = false,
    hideBottom: Bool = false, hideColored: Bool = false, level: Int = 0,
    source: DanmakuShieldSource = .builtin) {
    self.rules = rules; self.hideScrolling = hideScrolling; self.hideTop = hideTop
    self.hideBottom = hideBottom; self.hideColored = hideColored; self.level = level
    self.source = source
  }

  /// The list syntax this app used before rules carried a kind: plain text is a keyword and
  /// `/…/` a pattern. Kept for fixtures and for reading data written by older builds.
  public init(rules: [String], hideScrolling: Bool = false, hideTop: Bool = false,
    hideBottom: Bool = false, hideColored: Bool = false, level: Int = 0,
    source: DanmakuShieldSource = .builtin) {
    self.init(rules: rules.compactMap(DanmakuShieldRule.migrated(from:)), hideScrolling: hideScrolling,
      hideTop: hideTop, hideBottom: hideBottom, hideColored: hideColored, level: level, source: source)
  }

  private enum CodingKeys: String, CodingKey {
    case rules, shieldRules, source, hideScrolling, hideTop, hideBottom, hideColored, level, account
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Structured rules first; otherwise upgrade the old `[String]` list. Both are `rules` in
    // the old file format, so the new shape lives under its own key.
    if let structured = try? container.decodeIfPresent([DanmakuShieldRule].self, forKey: .shieldRules) {
      rules = structured
    } else if let legacy = try? container.decodeIfPresent([String].self, forKey: .rules) {
      rules = legacy.compactMap(DanmakuShieldRule.migrated(from:))
    } else {
      rules = []
    }
    source = (try? container.decodeIfPresent(DanmakuShieldSource.self, forKey: .source)) ?? .builtin
    hideScrolling = (try? container.decodeIfPresent(Bool.self, forKey: .hideScrolling)) ?? false
    hideTop = (try? container.decodeIfPresent(Bool.self, forKey: .hideTop)) ?? false
    hideBottom = (try? container.decodeIfPresent(Bool.self, forKey: .hideBottom)) ?? false
    hideColored = (try? container.decodeIfPresent(Bool.self, forKey: .hideColored)) ?? false
    level = (try? container.decodeIfPresent(Int.self, forKey: .level)) ?? 0
    account = (try? container.decodeIfPresent(DanmakuAccountShield.self, forKey: .account)) ?? nil
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(rules, forKey: .shieldRules)
    // Downgrade mirror: a build that predates structured rules decodes `rules` as `[String]`
    // and would otherwise fail and silently reset the user's whole list to empty.
    try container.encode(rules.compactMap(\.legacyRuleText), forKey: .rules)
    try container.encode(source, forKey: .source)
    try container.encode(hideScrolling, forKey: .hideScrolling)
    try container.encode(hideTop, forKey: .hideTop)
    try container.encode(hideBottom, forKey: .hideBottom)
    try container.encode(hideColored, forKey: .hideColored)
    try container.encode(level, forKey: .level)
    try container.encodeIfPresent(account, forKey: .account)
  }

  /// Normalises a typed rule: trimmed, bounded, and for `/…/` a pattern that compiles.
  /// Returns nil with a reason for rules that would never match or could not be evaluated.
  public static func validate(_ raw: String) -> Result<String, RuleError> {
    let rule = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !rule.isEmpty else { return .failure(.empty) }
    guard rule.count <= maximumValueLength else { return .failure(.tooLong) }
    if let pattern = regexPattern(rule) {
      guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
        return .failure(.invalidRegex)
      }
      // Patterns like ^(a+)+$ backtrack exponentially. Try them on inputs that provoke it.
      for probe in complexityProbes where Self.match(expression, in: probe, budget: 0.005) == nil {
        return .failure(.tooComplex)
      }
    }
    return .success(rule)
  }
  public enum RuleError: Error, Equatable, LocalizedError {
    case empty, tooLong, invalidRegex, tooComplex

    /// The one place these strings live: the settings window and the player panel both show them.
    public var errorDescription: String? {
      switch self {
      case .empty: "请先填入内容。"
      case .tooLong: "每条不超过 \(DanmakuShieldLimits.maximumValueLength) 个字符。"
      case .invalidRegex: "正则表达式无效，请检查括号与转义。"
      case .tooComplex: "这个正则可能非常慢（嵌套重复），请改写得更具体一些。"
      }
    }
  }

  static let complexityProbes = [
    String(repeating: "a", count: 40) + "!", String(repeating: "哈", count: 40) + "!",
    String(repeating: "ab", count: 30) + "!", String(repeating: "1", count: 40) + "x",
  ]

  /// Runs a pattern with a time budget: true / false for match / no match, nil when the budget
  /// ran out. `.reportProgress` lets the matcher stop in the middle of a long backtrack.
  /// `DispatchTime` rather than `Date`: this runs once per comment per pattern.
  static func match(_ expression: NSRegularExpression, in text: String, budget: TimeInterval) -> Bool? {
    let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(budget * 1_000_000_000)
    var matched = false, expired = false
    expression.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) {
      result, _, stop in
      if result != nil { matched = true; stop.pointee = true }
      else if DispatchTime.now().uptimeNanoseconds > deadline { expired = true; stop.pointee = true }
    }
    return expired && !matched ? nil : matched
  }

  static func regexPattern(_ rule: String) -> String? {
    guard rule.count >= 3, rule.hasPrefix("/"), rule.hasSuffix("/") else { return nil }
    return String(rule.dropFirst().dropLast())
  }

  /// A rule set ready to test lines; built once per change, not per comment.
  public func compiled() -> Matcher { Matcher(self) }

  public struct Matcher: @unchecked Sendable {
    // NSRegularExpression is immutable and documented thread-safe.
    let filter: DanmakuFilter
    /// Keywords bucketed by their first lowercased scalar. A comment only looks at the buckets
    /// for the characters it actually contains, so a thousand keywords cost a few dictionary
    /// lookups instead of a scan over every rule (measured: 1808 ms/s → 0.5 ms/s at 5000 rules).
    let keywordBuckets: [Unicode.Scalar: [String]]
    let expressions: [NSRegularExpression]
    let users: Set<String>
    /// Patterns that ran out of time once are switched off for this matcher (stored rules can
    /// predate validation, or hit a slow case on real text).
    private let disabled = OSAllocatedUnfairLock(initialState: Set<Int>())
    /// Per comment and pattern; a stuck pattern costs at most this once before it is disabled.
    static let budget: TimeInterval = 0.002

    init(_ filter: DanmakuFilter) {
      self.filter = filter
      var buckets: [Unicode.Scalar: [String]] = [:]
      var expressions: [NSRegularExpression] = []
      var users = Set<String>()
      switch filter.source {
      case .builtin:
        var keywords = 0, patterns = 0
        for rule in filter.rules where rule.enabled {
          guard rule.value.count <= DanmakuShieldLimits.maximumValueLength else { continue }
          switch rule.kind {
          case .keyword:
            guard keywords < DanmakuShieldLimits.keywordCap else { continue }
            let lowered = rule.value.lowercased()
            guard let first = lowered.unicodeScalars.first else { continue }
            buckets[first, default: []].append(lowered)
            keywords += 1
          case .pattern:
            guard patterns < DanmakuShieldLimits.patternCap else { continue }
            guard let expression = try? NSRegularExpression(pattern: rule.value, options: [.caseInsensitive]) else { continue }
            expressions.append(expression)
            patterns += 1
          case .userHash:
            guard users.count < DanmakuShieldLimits.userHashCap else { continue }
            users.insert(rule.value.lowercased())
          }
        }
      case .account:
        if let account = filter.account {
          let cap = DanmakuAccountShield.maximumRules
          for keyword in account.keywords.prefix(cap) {
            let lowered = keyword.lowercased()
            guard !lowered.isEmpty, let first = lowered.unicodeScalars.first else { continue }
            buckets[first, default: []].append(lowered)
          }
          // Patterns cost a regex evaluation per comment each; the account panel reports when
          // the list is longer than what is actually compiled.
          expressions = account.patterns.prefix(DanmakuShieldLimits.patternCap).compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
          }
          users = Set(account.users.prefix(cap).map { $0.lowercased() })
        }
      }
      self.keywordBuckets = buckets
      self.expressions = expressions
      self.users = users
    }

    public func allows(_ comment: DanmakuComment) -> Bool {
      switch comment.mode {
      case 4: if filter.hideBottom { return false }
      case 5: if filter.hideTop { return false }
      default: if filter.hideScrolling { return false }
      }
      if filter.hideColored, comment.color & 0xffffff != 0xffffff { return false }
      if filter.level > 0, let weight = comment.weight, weight < filter.level { return false }
      if !users.isEmpty, let hash = comment.userHash, users.contains(hash.lowercased()) { return false }
      if !keywordBuckets.isEmpty, matchesKeyword(comment.text) { return false }
      for (index, expression) in expressions.enumerated() where !disabled.withLock({ $0.contains(index) }) {
        switch DanmakuFilter.match(expression, in: comment.text, budget: Self.budget) {
        case true?: return false
        case false?: continue
        case nil: disabled.withLock { _ = $0.insert(index) }
        }
      }
      return true
    }

    private func matchesKeyword(_ text: String) -> Bool {
      let lowered = text.lowercased()
      var seen = Set<Unicode.Scalar>()
      for scalar in lowered.unicodeScalars where seen.insert(scalar).inserted {
        guard let bucket = keywordBuckets[scalar] else { continue }
        if bucket.contains(where: lowered.contains) { return true }
      }
      return false
    }
  }
}

/// One change to the user's shield. Every editor applies its change to the latest stored rule
/// set, so two open editors never overwrite each other with an older copy.
public enum DanmakuFilterEdit: Sendable, Equatable {
  public enum CommentType: Sendable, Equatable, CaseIterable { case scrolling, top, bottom, colored }
  case hide(CommentType, Bool)
  case level(Int)
  /// Switches which list applies. The other list is left untouched.
  case source(DanmakuShieldSource)
  /// A rule already checked with `DanmakuShieldRule.validated`; duplicates and rules over the
  /// per-kind limit are ignored.
  case addRule(DanmakuShieldRule)
  case removeRule(UUID)
  case setRuleEnabled(UUID, Bool)
  /// Import from the account list; applies as many as the per-kind limits allow.
  case importRules([DanmakuShieldRule])
}

extension DanmakuFilter {
  public func hides(_ type: DanmakuFilterEdit.CommentType) -> Bool {
    switch type {
    case .scrolling: hideScrolling
    case .top: hideTop
    case .bottom: hideBottom
    case .colored: hideColored
    }
  }

  /// How many rules of one kind are stored, enabled or not. Limits count stored rules so a
  /// disabled entry still occupies its slot — otherwise importing twice could double the list.
  public func count(of kind: DanmakuShieldRuleKind) -> Int {
    rules.count { $0.kind == kind }
  }

  public func canAdd(_ rule: DanmakuShieldRule) -> Bool {
    guard !rule.value.isEmpty,
      rule.value.count <= DanmakuShieldLimits.maximumValueLength else { return false }
    return count(of: rule.kind) < DanmakuShieldLimits.cap(for: rule.kind)
  }

  public func applying(_ edit: DanmakuFilterEdit) -> DanmakuFilter {
    var result = self
    switch edit {
    case .hide(.scrolling, let on): result.hideScrolling = on
    case .hide(.top, let on): result.hideTop = on
    case .hide(.bottom, let on): result.hideBottom = on
    case .hide(.colored, let on): result.hideColored = on
    case .level(let level): result.level = min(10, max(0, level))
    case .source(let source): result.source = source
    case .addRule(let rule):
      guard result.canAdd(rule), !result.rules.contains(where: { $0.identity == rule.identity }) else { break }
      result.rules.append(rule)
    case .removeRule(let id):
      result.rules.removeAll { $0.id == id }
    case .setRuleEnabled(let id, let enabled):
      guard let index = result.rules.firstIndex(where: { $0.id == id }) else { break }
      result.rules[index].enabled = enabled
    case .importRules(let rules):
      for rule in rules where result.canAdd(rule) {
        guard !result.rules.contains(where: { $0.identity == rule.identity }) else { continue }
        result.rules.append(rule)
      }
    }
    return result
  }
}

/// An account rule that was dropped while parsing, kept so the settings window can show what
/// Bilibili had and why it is not applied.
public struct DanmakuAccountRejected: Codable, Equatable, Sendable {
  public let value: String
  public let reason: String

  public init(value: String, reason: String) {
    self.value = value
    self.reason = reason
  }
}

/// The account's own shield list on Bilibili (keywords, regular expressions and blocked users),
/// read with `/x/dm/filter/user`. Read-only: edits stay on Bilibili, but the app can copy the
/// list into its own editable one.
public struct DanmakuAccountShield: Equatable, Sendable, Codable {
  public var keywords: [String]
  /// Bare patterns (no slashes) that compiled and passed the backtracking probe.
  public var patterns: [String]
  /// Hashed sender ids as they appear in danmaku XML.
  public var users: [String]
  /// Patterns skipped as invalid or too slow. Always `rejected` entries with a pattern reason.
  public var skipped: Int
  public var syncedAt: Date
  /// Deprecated: `DanmakuFilter.source` now decides whether the account list applies. Kept so
  /// caches written by older builds still decode; always written as true.
  public var enabled: Bool
  /// Entries Bilibili sent that the app cannot apply, with the reason.
  public var rejected: [DanmakuAccountRejected]
  /// `type` values this build does not understand, deduplicated and sorted.
  public var unsupportedTypes: [Int]
  public static let maximumRules = 5_000

  public init(keywords: [String] = [], patterns: [String] = [], users: [String] = [], skipped: Int = 0,
    syncedAt: Date = Date(), enabled: Bool = true, rejected: [DanmakuAccountRejected] = [],
    unsupportedTypes: [Int] = []) {
    self.keywords = keywords; self.patterns = patterns; self.users = users
    self.skipped = skipped; self.syncedAt = syncedAt; self.enabled = enabled
    self.rejected = rejected; self.unsupportedTypes = unsupportedTypes
  }

  public var count: Int { keywords.count + patterns.count + users.count }

  private enum CodingKeys: String, CodingKey {
    case keywords, patterns, users, skipped, syncedAt, enabled, rejected, unsupportedTypes
  }

  /// A cache written before `rejected` existed must still decode, otherwise the first launch
  /// after an update would treat a perfectly good list as missing and re-sync.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    keywords = (try? container.decodeIfPresent([String].self, forKey: .keywords)) ?? []
    patterns = (try? container.decodeIfPresent([String].self, forKey: .patterns)) ?? []
    users = (try? container.decodeIfPresent([String].self, forKey: .users)) ?? []
    skipped = (try? container.decodeIfPresent(Int.self, forKey: .skipped)) ?? 0
    syncedAt = (try? container.decodeIfPresent(Date.self, forKey: .syncedAt)) ?? Date()
    enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    rejected = (try? container.decodeIfPresent([DanmakuAccountRejected].self, forKey: .rejected)) ?? []
    unsupportedTypes = (try? container.decodeIfPresent([Int].self, forKey: .unsupportedTypes)) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(keywords, forKey: .keywords)
    try container.encode(patterns, forKey: .patterns)
    try container.encode(users, forKey: .users)
    try container.encode(skipped, forKey: .skipped)
    try container.encode(syncedAt, forKey: .syncedAt)
    try container.encode(enabled, forKey: .enabled)
    try container.encode(rejected, forKey: .rejected)
    try container.encode(unsupportedTypes, forKey: .unsupportedTypes)
  }

  /// `data.rule`: type 0 keyword, 1 regular expression, 2 user hash.
  /// A missing or malformed `rule` is an error (the cached list is kept); null or [] is an
  /// account with no rules.
  public static func parse(_ data: [String: Any], now: Date = Date()) throws -> DanmakuAccountShield {
    let rules: [[String: Any]]
    if data["rule"] is NSNull { rules = [] }
    else if let list = data["rule"] as? [[String: Any]] { rules = list }
    else { throw BiliError.invalidResponse("Invalid danmaku shield list") }
    var shield = DanmakuAccountShield(syncedAt: now)
    var seen = Set<String>()
    var unsupported = Set<Int>()
    for rule in rules.prefix(maximumRules) {
      let raw = rule["filter"] as? String ?? ""
      let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let type = (rule["type"] as? NSNumber)?.intValue ?? -1
      guard type == 0 || type == 1 || type == 2 else {
        if type >= 0 { unsupported.insert(type) }
        continue
      }
      guard !text.isEmpty else {
        shield.rejected.append(DanmakuAccountRejected(value: String(raw.prefix(maximumValueLength)), reason: "空规则"))
        continue
      }
      guard text.count <= maximumValueLength else {
        shield.rejected.append(DanmakuAccountRejected(value: String(text.prefix(maximumValueLength)), reason: "超过字数上限"))
        continue
      }
      guard seen.insert("\(type):\(text)").inserted else { continue }
      switch type {
      case 0: shield.keywords.append(text)
      case 1:
        switch DanmakuFilter.validate("/" + text + "/") {
        case .success: shield.patterns.append(text)
        case .failure(let error):
          shield.skipped += 1
          let reason = switch error {
          case .tooComplex: "正则过慢"
          case .tooLong: "正则过长"
          default: "正则无效"
          }
          shield.rejected.append(DanmakuAccountRejected(value: text, reason: reason))
        }
      default: shield.users.append(text.lowercased())
      }
    }
    shield.unsupportedTypes = unsupported.sorted()
    return shield
  }

  private static var maximumValueLength: Int { DanmakuShieldLimits.maximumValueLength }
}

extension BiliService {
  /// The signed-in account's danmaku shield list (needs the Web login).
  public func danmakuAccountShield(expectedIdentity: AuthSnapshot) async throws -> DanmakuAccountShield {
    try checkRESTIdentity(expectedIdentity)
    let data = try await json("/x/dm/filter/user")
    try checkRESTIdentity(expectedIdentity)
    return try DanmakuAccountShield.parse(data)
  }
}
