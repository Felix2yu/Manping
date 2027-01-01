import Foundation

/// B 站视频主键从 aid 迁到 BV 号后的互转。App 推荐卡片只带 aid，而观看状态缓存以 BV 号为键，
/// 因此卡片需要在本地换算出 BV 号才能命中「已看」与进度。算法使用现行的 51 位编码，
/// 对 2020 年后的随机 aid 同样有效。
public enum BiliVideoID {
  private static let alphabet = Array(
    "FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")
  private static let encodeMap = [8, 7, 0, 5, 1, 3, 2, 4, 6]
  private static let xorCode: UInt64 = 23_442_827_791_579
  private static let maxAID: UInt64 = 1 << 51

  public static func bvid(fromAid aid: Int64) -> String? {
    guard aid > 0, UInt64(aid) < maxAID else { return nil }
    var code = (maxAID | UInt64(aid)) ^ xorCode
    var body = [Character](repeating: "0", count: encodeMap.count)
    for position in encodeMap {
      body[position] = alphabet[Int(code % UInt64(alphabet.count))]
      code /= UInt64(alphabet.count)
    }
    return "BV1" + String(body)
  }

  /// Recovers a video identity from a Bilibili link when the dynamic card omits `bvid`/`avid`.
  /// Personal dynamics (`DynAllPersonal`) can carry only `uri`/`jump_url`, so without this the
  /// cover cannot query bili-history and the 已看 mark is missing.
  public static func videoIdentity(from raw: String?) -> (bvid: String, aid: Int64?)? {
    guard let raw, !raw.isEmpty else { return nil }
    if let bvid = bvid(from: raw) { return (bvid, nil) }
    if let aid = aid(from: raw) { return (bvid(fromAid: aid) ?? "", aid) }
    return nil
  }

  public static func bvid(from raw: String) -> String? {
    guard let match = raw.firstMatch(of: /BV[0-9A-Za-z]{10}/) else { return nil }
    return String(match.output)
  }

  public static func aid(from raw: String) -> Int64? {
    let patterns: [Regex<(Substring, Substring)>] = [
      /av(\d+)/,
      /[?&]aid=(\d+)/,
      /bilibili:\/\/video\/(\d+)/,
      /\/video\/(\d+)/,
    ]
    for pattern in patterns {
      guard let match = raw.firstMatch(of: pattern), let aid = Int64(match.1), aid > 0 else { continue }
      return aid
    }
    return nil
  }
}
