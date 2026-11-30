import Foundation

/// Where the danmaku shield rules come from. Exactly one source applies at a time: the user's own
/// in-app list, or the list synced from the signed-in Bilibili account. They are never merged,
/// so switching sides is a complete replacement rather than an addition.
public enum DanmakuShieldSource: String, Codable, Sendable, CaseIterable {
  case builtin
  case account

  public var title: String {
    switch self {
    case .builtin: "内置列表"
    case .account: "账号列表"
    }
  }
}

public enum DanmakuShieldRuleKind: String, Codable, Sendable, CaseIterable {
  case keyword
  case pattern
  case userHash

  public var title: String {
    switch self {
    case .keyword: "关键词"
    case .pattern: "正则"
    case .userHash: "用户"
    }
  }

  /// The placeholder shown in the editor's text field.
  public var prompt: String {
    switch self {
    case .keyword: "包含这个词就隐藏"
    case .pattern: "正则，无需斜杠，如 哈{3,}"
    case .userHash: "发送者哈希，来自弹幕属性"
    }
  }
}

/// One entry of the user's own shield list. `keyword` matches a case-insensitive substring,
/// `pattern` is a bare regular expression, and `userHash` hides everything one sender wrote.
public struct DanmakuShieldRule: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public var kind: DanmakuShieldRuleKind
  /// Keyword text, a bare pattern (no surrounding slashes), or a lowercased sender hash.
  public var value: String
  public var enabled: Bool
  /// Why an entry is off, e.g. a rule migrated from a format that allowed invalid patterns.
  public var note: String
  public var addedAt: Date

  public init(id: UUID = UUID(), kind: DanmakuShieldRuleKind, value: String, enabled: Bool = true,
    note: String = "", addedAt: Date = Date()) {
    self.id = id
    self.kind = kind
    self.value = value
    self.enabled = enabled
    self.note = note
    self.addedAt = addedAt
  }
}

public enum DanmakuShieldLimits {
  public static let maximumValueLength = 200
  /// Keywords are matched through a first-character index, sender hashes are a set lookup, and
  /// patterns cost a regex evaluation per comment each. Capping them together would either waste
  /// headroom or let patterns quietly cost two orders of magnitude more than everything else.
  /// Measured on a 300-comment second (`docs/DanmakuShield.md`): 5000 keywords ≈ 0.5 ms, 5000
  /// hashes ≈ 0.2 ms, 300 patterns ≈ 77 ms. Only patterns need a low ceiling.
  public static let keywordCap = 5_000
  public static let patternCap = 300
  public static let userHashCap = 5_000

  public static func cap(for kind: DanmakuShieldRuleKind) -> Int {
    switch kind {
    case .keyword: keywordCap
    case .pattern: patternCap
    case .userHash: userHashCap
    }
  }
}

extension DanmakuShieldRule {
  /// Two rules with the same identity mean the same thing; the editor and the importer both use
  /// this to skip duplicates.
  public var identity: String {
    switch kind {
    case .keyword, .userHash: kind.rawValue + ":" + value.lowercased()
    case .pattern: kind.rawValue + ":" + value
    }
  }

  /// The old `[String]` syntax, for the compatibility mirror written by `DanmakuFilter.encode`.
  /// Sender hashes have no old spelling and are therefore not mirrored.
  public var legacyRuleText: String? {
    guard enabled else { return nil }
    switch kind {
    case .keyword: return value
    case .pattern: return "/" + value + "/"
    case .userHash: return nil
    }
  }

  /// Normalises and checks one typed value. `.pattern` strips surrounding slashes so `/哈{3,}/`
  /// and `哈{3,}` mean the same thing.
  public static func validated(kind: DanmakuShieldRuleKind,
    value raw: String) -> Result<DanmakuShieldRule, DanmakuFilter.RuleError> {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch kind {
    case .keyword, .userHash:
      guard !trimmed.isEmpty else { return .failure(.empty) }
      guard trimmed.count <= DanmakuShieldLimits.maximumValueLength else { return .failure(.tooLong) }
      let value = kind == .userHash ? trimmed.lowercased() : trimmed
      return .success(DanmakuShieldRule(kind: kind, value: value))
    case .pattern:
      let body = DanmakuFilter.regexPattern(trimmed) ?? trimmed
      guard !body.isEmpty else { return .failure(.empty) }
      guard body.count <= DanmakuShieldLimits.maximumValueLength else { return .failure(.tooLong) }
      switch DanmakuFilter.validate("/" + body + "/") {
      case .success: return .success(DanmakuShieldRule(kind: .pattern, value: body))
      case .failure(let error): return .failure(error)
      }
    }
  }

  /// Upgrades one entry of the old `[String]` list. A `/regex/` that no longer compiles is kept
  /// but switched off, so the text the user typed is never silently thrown away.
  public static func migrated(from raw: String) -> DanmakuShieldRule? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard trimmed.count <= DanmakuShieldLimits.maximumValueLength else {
      return DanmakuShieldRule(kind: .keyword, value: trimmed, enabled: false, note: "超过字数上限，已停用")
    }
    guard trimmed.count >= 2, trimmed.hasPrefix("/"), trimmed.hasSuffix("/") else {
      return DanmakuShieldRule(kind: .keyword, value: trimmed)
    }
    let body = String(trimmed.dropFirst().dropLast())
    switch validated(kind: .pattern, value: body) {
    case .success(let rule): return rule
    case .failure(let error):
      let note = switch error {
      case .tooComplex: "正则过慢，已停用"
      case .tooLong: "正则过长，已停用"
      default: "正则无效，已停用"
      }
      return DanmakuShieldRule(kind: .pattern, value: body, enabled: false, note: note)
    }
  }
}

/// What an import from the account list would add. Computed without touching any store so the
/// editor can show the outcome before anything is written.
public struct DanmakuShieldImportResult: Equatable, Sendable {
  public let rules: [DanmakuShieldRule]
  /// Entries the local list already had.
  public let alreadyPresent: Int
  /// Entries dropped because the per-kind cap was reached.
  public let overQuota: Int

  public var added: Int { rules.count }
  public var isEmpty: Bool { rules.isEmpty && alreadyPresent == 0 && overQuota == 0 }
}

public enum DanmakuShieldImport {
  /// Maps the account's keywords, patterns and sender hashes onto the local rule shape.
  /// Invalid account patterns come along switched off with the reason attached, so an import
  /// never hides a rule that exists somewhere else.
  public static func plan(from shield: DanmakuAccountShield,
    existing: [DanmakuShieldRule]) -> DanmakuShieldImportResult {
    var counts: [DanmakuShieldRuleKind: Int] = [:]
    var seen = Set<String>()
    for rule in existing {
      counts[rule.kind, default: 0] += 1
      seen.insert(rule.identity)
    }
    var accepted: [DanmakuShieldRule] = []
    var alreadyPresent = 0
    var overQuota = 0

    func offer(_ rule: DanmakuShieldRule) {
      guard seen.insert(rule.identity).inserted else { alreadyPresent += 1; return }
      let used = counts[rule.kind, default: 0]
      guard used < DanmakuShieldLimits.cap(for: rule.kind) else { overQuota += 1; return }
      counts[rule.kind] = used + 1
      accepted.append(rule)
    }

    for keyword in shield.keywords { offer(DanmakuShieldRule(kind: .keyword, value: keyword)) }
    for pattern in shield.patterns { offer(DanmakuShieldRule(kind: .pattern, value: pattern)) }
    for user in shield.users { offer(DanmakuShieldRule(kind: .userHash, value: user.lowercased())) }
    for rejected in shield.rejected {
      let rule = DanmakuShieldRule(kind: .pattern, value: rejected.value, enabled: false, note: rejected.reason)
      offer(rule)
    }
    return DanmakuShieldImportResult(rules: accepted, alreadyPresent: alreadyPresent, overQuota: overQuota)
  }
}
