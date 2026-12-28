import Foundation

public struct LiveMedal: Sendable, Equatable {
  public let level: Int64
  public let name: String
  public let anchorName: String
  public let anchorID: Int64
  public let color: Int64
  public let borderColor: Int64
  public let startColor: Int64
  public let endColor: Int64
  public let guardLevel: Int64
  public let lighted: Bool
  public init?(_ data: LiveJSON) {
    guard let name = data["medal_name"].string, !name.isEmpty else { return nil }
    self.name = name
    level = data["level"].int64 ?? 0
    anchorName = data["anchor_name"].string ?? ""
    anchorID = data["target_id"].int64 ?? 0
    color = data["medal_color"].int64 ?? 0x3e6fd8
    borderColor = data["medal_color_border"].int64 ?? color
    startColor = data["medal_color_start"].int64 ?? color
    endColor = data["medal_color_end"].int64 ?? color
    guardLevel = data["guard_level"].int64 ?? 0
    lighted = data["is_lighted"].int64 == 1
  }
  init(_ values: [Any]) {
    func value(_ i: Int) -> Any? { values.indices.contains(i) ? values[i] : nil }
    level = JSONValue.int64(value(0)) ?? 0
    name = value(1) as? String ?? ""
    anchorName = value(2) as? String ?? ""
    color = JSONValue.int64(value(4)) ?? 0
    borderColor = JSONValue.int64(value(7)) ?? 0
    startColor = JSONValue.int64(value(8)) ?? 0
    endColor = JSONValue.int64(value(9)) ?? 0
    guardLevel = JSONValue.int64(value(10)) ?? 0
    lighted = JSONValue.int64(value(11)) == 1
    anchorID = JSONValue.int64(value(12)) ?? 0
  }
}

public struct LiveDanmaku: Sendable, Equatable {
  public let uid: Int64
  public let user: String
  public let text: String
  public let color: UInt32
  public let mode: Int64
  public let medal: LiveMedal?
  public let guardLevel: Int64
  public let id: String?
  public let emotes: LiveJSON
  public let roomEmote: LiveJSON
  public let reply: LiveJSON
  public let dmType: Int64
  public let emoticonUnique: String?
  public let timestamp: Int64?
  public init(
    uid: Int64 = 0, user: String, text: String, color: UInt32 = 0xffffff, mode: Int64 = 1,
    medal: LiveMedal? = nil, guardLevel: Int64 = 0, id: String? = nil, emotes: LiveJSON = .null,
    roomEmote: LiveJSON = .null, reply: LiveJSON = .null, dmType: Int64 = 0,
    emoticonUnique: String? = nil, timestamp: Int64? = nil
  ) {
    self.uid = uid
    self.user = user
    self.text = text
    self.color = color
    self.mode = mode
    self.medal = medal
    self.guardLevel = guardLevel
    self.id = id
    self.emotes = emotes
    self.roomEmote = roomEmote
    self.reply = reply
    self.dmType = dmType
    self.emoticonUnique = emoticonUnique
    self.timestamp = timestamp
  }
  public func isOwn(accountMid: Int64?) -> Bool {
    accountMid != nil && uid > 0 && uid == accountMid
  }
}

extension LiveChatPacket {
  static func value(_ object: Any?) -> LiveJSON {
    guard let object, JSONSerialization.isValidJSONObject([object]),
      let raw = try? JSONSerialization.data(withJSONObject: [object]),
      let value = try? JSONDecoder().decode([LiveJSON].self, from: raw).first
    else { return .null }
    return value
  }
}
