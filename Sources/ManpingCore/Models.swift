import Foundation

public struct Video: Codable, Identifiable, Equatable, Sendable {
  public var id: String { aid.map { "av\($0)" } ?? bvid }
  /// 观看状态缓存以 BV 号为键。推荐等 App 卡片只给 aid，按 aid 换算，避免已看标记与进度落空。
  public var watchBVID: String {
    if !bvid.isEmpty { return bvid }
    guard let aid else { return "" }
    return BiliVideoID.bvid(fromAid: aid) ?? ""
  }
  public let bvid: String
  public let aid: Int64?
  public let authorID: Int64?
  public let avatar: URL?
  public let title: String
  public let cover: URL?
  public let author: String
  public let duration: Int
  public let views: Int
  public let cid: Int64?
  public let description: String?
  public let publishedAt: Int64?
  public let subtitle: String?
  public let recommendationReason: String?
  public let viewsText: String?
  public let partitionID: Int?
  public let partitionName: String?
  public let subpartitionID: Int?
  public let subpartitionName: String?
  /// 会员 / 付费 / 充电专属等需要特定权益才能观看的内容；普通视频保持 false。
  public let isMemberOnly: Bool
  public init(
    bvid: String, title: String, cover: URL? = nil, author: String = "", duration: Int = 0,
    views: Int = 0, cid: Int64? = nil, description: String? = nil,
    aid: Int64? = nil, authorID: Int64? = nil, avatar: URL? = nil,
    publishedAt: Int64? = nil, subtitle: String? = nil, recommendationReason: String? = nil,
    viewsText: String? = nil, partitionID: Int? = nil, partitionName: String? = nil,
    subpartitionID: Int? = nil, subpartitionName: String? = nil,
    isMemberOnly: Bool = false
  ) {
    self.aid = aid
    self.authorID = authorID
    self.avatar = avatar
    self.bvid = bvid
    self.title = title
    self.cover = cover
    self.author = author
    self.duration = duration
    self.views = views
    self.cid = cid
    self.description = description
    self.publishedAt = publishedAt
    self.subtitle = subtitle
    self.recommendationReason = recommendationReason
    self.viewsText = viewsText
    self.partitionID = partitionID
    self.partitionName = partitionName
    self.subpartitionID = subpartitionID
    self.subpartitionName = subpartitionName
    self.isMemberOnly = isMemberOnly
  }
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    bvid = try values.decode(String.self, forKey: .bvid)
    aid = try values.decodeIfPresent(Int64.self, forKey: .aid)
    authorID = try values.decodeIfPresent(Int64.self, forKey: .authorID)
    avatar = try values.decodeIfPresent(URL.self, forKey: .avatar)
    title = try values.decode(String.self, forKey: .title)
    cover = try values.decodeIfPresent(URL.self, forKey: .cover)
    author = try values.decode(String.self, forKey: .author)
    duration = try values.decode(Int.self, forKey: .duration)
    views = try values.decode(Int.self, forKey: .views)
    cid = try values.decodeIfPresent(Int64.self, forKey: .cid)
    description = try values.decodeIfPresent(String.self, forKey: .description)
    publishedAt = try values.decodeIfPresent(Int64.self, forKey: .publishedAt)
    subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
    recommendationReason = try values.decodeIfPresent(String.self, forKey: .recommendationReason)
    viewsText = try values.decodeIfPresent(String.self, forKey: .viewsText)
    partitionID = try values.decodeIfPresent(Int.self, forKey: .partitionID)
    partitionName = try values.decodeIfPresent(String.self, forKey: .partitionName)
    subpartitionID = try values.decodeIfPresent(Int.self, forKey: .subpartitionID)
    subpartitionName = try values.decodeIfPresent(String.self, forKey: .subpartitionName)
    // 旧缓存没有该字段，缺省按普通视频处理，保证已有数据仍可解码。
    isMemberOnly = try values.decodeIfPresent(Bool.self, forKey: .isMemberOnly) ?? false
  }
  enum CodingKeys: String, CodingKey {
    case bvid, aid, authorID, avatar, title, cover, author, duration, views, cid, description
    case publishedAt, subtitle, recommendationReason, viewsText
    case partitionID, partitionName, subpartitionID, subpartitionName, isMemberOnly
  }
  /// 归一化各接口的会员专享 / 付费专享标记：只认明确的观看权限限制字段与角标文案，
  /// 不把仅表示「UP 主接受充电」的 `rights.elec` 当作专享。
  public static func memberOnly(in object: [String: Any]) -> Bool {
    if let rights = object["rights"] as? [String: Any] {
      for key in ["pay", "ugc_pay", "arc_pay"] where memberOnlyFlag(rights[key]) { return true }
    }
    for key in [
      "is_upower_exclusive", "is_chargeable_season", "is_pay", "is_charge_video", "is_charging_arc",
    ] {
      if memberOnlyFlag(object[key]) { return true }
    }
    for key in [
      "badge", "badge_v2", "badgepay", "corner_mark_style", "left_corner_mark_style",
      "left_cover_badge_style", "right_cover_badge_style", "cover_badge", "cover_badge2",
    ] {
      let value = object[key]
      if memberOnlyFlag(value) || badgeMentionsMemberOnly(badgeText(value)) { return true }
    }
    return false
  }
  /// 解析布尔 / 数字 / 文案式标记；字符串 "pay" / "vip" 等同样视为专享标记。
  public static func memberOnlyFlag(_ value: Any?) -> Bool {
    if let number = value as? NSNumber { return number.int64Value != 0 }
    guard let text = value as? String else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty else { return false }
    if let number = Int64(trimmed) { return number != 0 }
    if ["true", "pay", "paid", "vip", "member"].contains(trimmed) { return true }
    return badgeMentionsMemberOnly(text)
  }
  public static func badgeText(_ value: Any?) -> String? {
    if let text = value as? String { return text }
    if let object = value as? [String: Any] { return object["text"] as? String }
    return nil
  }
  public static func badgeMentionsMemberOnly(_ text: String?) -> Bool {
    guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
    else { return false }
    return ["会员", "付费", "充电专属", "充电专享"].contains { raw.contains($0) }
  }
  public static func parse(_ object: [String: Any]) throws -> Video {
    try parse(object, memberOnly: nil)
  }
  static func parse(_ object: [String: Any], memberOnly override: Bool?) throws -> Video {
    let bvid = object["bvid"] as? String ?? ""
    let aid = JSONValue.int64(object["aid"])
    guard !bvid.isEmpty || (aid ?? 0) > 0, let title = object["title"] as? String
    else { throw BiliError.invalidResponse("Missing video identifier/title") }
    let owner = object["owner"] as? [String: Any]
    let stat = object["stat"] as? [String: Any]
    let rawCover = (object["pic"] as? String) ?? ""
    let partition = Self.partitionMetadata(
      legacyID: object["tid"], legacyName: object["tname"],
      currentID: object["tid_v2"], currentName: object["tname_v2"],
      secondaryID: object["sub_tid"], secondaryName: object["sub_tname"])
    return Video(
      bvid: bvid,
      title: title.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
      cover: URL(string: rawCover.hasPrefix("//") ? "https:" + rawCover : rawCover),
      author: (owner?["name"] as? String) ?? (object["author"] as? String) ?? "",
      duration: (object["duration"] as? Int) ?? 0,
      views: (stat?["view"] as? Int) ?? (object["play"] as? Int) ?? 0,
      cid: JSONValue.int64(object["cid"]), description: object["desc"] as? String,
      aid: aid, authorID: JSONValue.int64(owner?["mid"]), avatar: JSONValue.url(owner?["face"]),
      // 空间投稿列表（arc/search 的 vlist）只带 created；其余接口用 pubdate / ctime。
      publishedAt: JSONValue.int64(object["pubdate"] ?? object["ctime"] ?? object["created"]),
      subtitle: object["subtitle"] as? String ?? object["pubdate_text"] as? String,
      recommendationReason: (object["rcmd_reason"] as? [String: Any])?["content"] as? String
        ?? (object["rcmd_reason_style"] as? [String: Any])?["text"] as? String
        ?? object["rcmd_reason"] as? String,
      partitionID: partition.id, partitionName: partition.name,
      subpartitionID: partition.secondaryID, subpartitionName: partition.secondaryName,
      isMemberOnly: override ?? Self.memberOnly(in: object))
  }

  static func partitionMetadata(
    legacyID: Any?, legacyName: Any?, currentID: Any? = nil, currentName: Any? = nil,
    secondaryID: Any? = nil, secondaryName: Any? = nil
  ) -> (id: Int?, name: String?, secondaryID: Int?, secondaryName: String?) {
    func name(_ value: Any?) -> String? {
      let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? nil : text
    }
    let legacy = JSONValue.positiveInt(legacyID)
    let current = JSONValue.positiveInt(currentID)
    let secondary = JSONValue.positiveInt(secondaryID)
    if let current {
      let legacyIsSecondary = legacy.map { $0 != current } ?? false
      return (current, name(currentName), secondary ?? (legacyIsSecondary ? legacy : nil),
        name(secondaryName) ?? (legacyIsSecondary ? name(legacyName) : nil))
    }
    return (legacy, name(legacyName), secondary, name(secondaryName))
  }
}
public enum BiliError: LocalizedError {
  case http(Int)
  case api(Int, String)
  case invalidResponse(String)
  case dependency(String)
  case process(Int32, String)
  public var errorDescription: String? {
    switch self {
    case .http(let code): return "服务器返回错误（HTTP \(code)）"
    case .api(let code, let message): return "哔哩哔哩 \(code)：\(message)"
    case .invalidResponse(let message), .dependency(let message): return Self.forPeople(message)
    case .process(let code, let message): return "FFmpeg 出错（\(code)）：\(message)"
    }
  }
  /// Messages the app wrote for people (Chinese text) are shown as they are; English parse diagnostics become one sentence.
  private static func forPeople(_ message: String) -> String {
    message.range(of: "\\p{Han}", options: .regularExpression) != nil ? message : "服务返回了无法识别的数据，请稍后重试。"
  }
}

// JSON identifiers can be encoded as either numbers or decimal strings by App endpoints.
enum JSONValue {
  static func int64(_ value: Any?) -> Int64? {
    if let string = value as? String { return Int64(string) }
    return (value as? NSNumber)?.int64Value
  }
  static func int(_ value: Any?) -> Int { Int(int64(value) ?? 0) }
  static func positiveInt(_ value: Any?) -> Int? {
    guard let value = int64(value), value > 0, value <= Int64(Int.max) else { return nil }
    return Int(value)
  }
  static func url(_ value: Any?) -> URL? {
    guard let raw = value as? String, !raw.isEmpty,
      let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
      ["https", "http"].contains(url.scheme ?? ""), url.host != nil
    else { return nil }
    return url
  }
}
