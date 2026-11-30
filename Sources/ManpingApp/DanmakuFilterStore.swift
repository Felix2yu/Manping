import Combine
import Foundation
import ManpingCore

/// The user's danmaku shield (comment types, smart-shield level, and the built-in rule list of
/// keywords, `/regex/` patterns and sender hashes), kept outside the settings catalog like the
/// display area. It is the one source that the settings window's 屏蔽 section, the player's
/// danmaku panel and every player read. Editors send single changes (`DanmakuFilterEdit`),
/// applied to the latest rules, so one editor never writes back an older copy over what the
/// other just added.
@MainActor final class DanmakuFilterStore: ObservableObject {
  static let shared = DanmakuFilterStore()
  /// UserDefaults key (unchanged from earlier builds).
  static let key = "Manping.danmakuFilter"
  @Published private(set) var filter: DanmakuFilter
  /// Re-filters the open players after a change (set by `AppModel`).
  var onChange: (() -> Void)?
  /// Fired after a write that reached the store; sync uses it to schedule a publish. Kept separate
  /// from `onChange` so the players and the sync engine do not depend on each other.
  var didPersist: (() -> Void)?
  private let defaults: any PreferencesStore

  init(defaults: any PreferencesStore? = nil) {
    self.defaults = defaults ?? PerformanceEnvironment.defaults
    if let data = self.defaults.data(forKey: Self.key),
      let stored = try? JSONDecoder().decode(DanmakuFilter.self, from: data) {
      var local = stored; local.account = nil
      filter = local
    } else {
      filter = DanmakuFilter()
    }
  }

  func apply(_ edit: DanmakuFilterEdit) {
    var next = filter.applying(edit)
    next.account = nil
    guard next != filter else { return }
    filter = next
    if let data = try? JSONEncoder().encode(next) {
      defaults.set(data, forKey: Self.key)
      didPersist?()
    }
    onChange?()
  }

  /// Replaces the whole shield with a merged one from another device. The account list is never
  /// stored, so it is cleared here as well.
  @discardableResult
  func replace(with next: DanmakuFilter) -> Bool {
    var candidate = next
    candidate.account = nil
    guard candidate != filter else { return false }
    let previous = filter
    filter = candidate
    guard let data = try? JSONEncoder().encode(candidate) else {
      filter = previous
      return false
    }
    defaults.set(data, forKey: Self.key)
    didPersist?()
    onChange?()
    return true
  }

  /// Copies the account's list into the built-in one and switches to it, because importing is
  /// what the user meant by replacing the list they cannot edit. The plan is computed against
  /// the current rules, so the caller can report entries that were already present or did not
  /// fit the per-kind limits.
  @discardableResult
  func importAccountRules(_ shield: DanmakuAccountShield) -> DanmakuShieldImportResult {
    let plan = DanmakuShieldImport.plan(from: shield, existing: filter.rules)
    apply(.importRules(plan.rules))
    if filter.source != .builtin { apply(.source(.builtin)) }
    return plan
  }
}
