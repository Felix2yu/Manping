import Foundation

public struct LiveChatLine: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case danmaku
    case notice
  }
  public let id: Int
  public let user: String
  public let text: String
  public let kind: Kind
  public let danmakuID: String?
  public let medal: LiveMedal?
  public let guardLevel: Int64
  public let emotes: LiveJSON
  public let roomEmote: LiveJSON
  public let reply: LiveJSON
  public let isOwn: Bool
}

/// Bounded read-only chat history shared by App and Core tests.
public struct LiveChatHistory: Sendable {
  public private(set) var lines: [LiveChatLine] = []
  private var nextID = 0
  private var seenDanmakuIDs: Set<String> = []
  private var seenOrder: [String] = []
  public init() {}
  public mutating func add(
    user: String, text: String, kind: LiveChatLine.Kind,
    danmakuID: String? = nil, medal: LiveMedal? = nil,
    guardLevel: Int64 = 0, emotes: LiveJSON = .null, roomEmote: LiveJSON = .null,
    reply: LiveJSON = .null, isOwn: Bool = false
  ) {
    if let danmakuID, !danmakuID.isEmpty {
      guard seenDanmakuIDs.insert(danmakuID).inserted else { return }
      seenOrder.append(danmakuID)
      if seenOrder.count > 4096 { seenDanmakuIDs.remove(seenOrder.removeFirst()) }
    }
    nextID += 1
    lines.append(
      LiveChatLine(
        id: nextID, user: user, text: text, kind: kind, danmakuID: danmakuID,
        medal: medal, guardLevel: guardLevel, emotes: emotes,
        roomEmote: roomEmote, reply: reply, isOwn: isOwn))
    if lines.count > 200 { lines.removeFirst(lines.count - 200) }
  }
  public mutating func add(_ message: LiveDanmaku, accountMid: Int64?) {
    add(
      user: message.user, text: message.text, kind: .danmaku, danmakuID: message.id,
      medal: message.medal, guardLevel: message.guardLevel, emotes: message.emotes,
      roomEmote: message.roomEmote, reply: message.reply,
      isOwn: message.isOwn(accountMid: accountMid))
  }
}

extension LiveChatLine {
  /// Inline room emotes decoded from the danmaku's emote metadata (display only).
  public var inlineEmotes: [RPCEmote] {
    guard case .object(let entries) = emotes else { return [] }
    return entries.sorted { $0.key < $1.key }.compactMap { token, value in
      guard let url = value["url"].string,
        let data = try? JSONEncoder().encode(["text": token, "image": url])
      else { return nil }
      return try? JSONDecoder().decode(RPCEmote.self, from: data)
    }
  }
}
