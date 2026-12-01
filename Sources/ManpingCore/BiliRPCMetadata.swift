// Adapted from BiliKernel 22fdf8ca (GPL-3.0), Copyright (c) Richasy.
import BiliProtocol
import Foundation
import GRPCCore
import SwiftProtobuf

/// One gRPC metadata instance per installation; builds binary x-bili-*-bin headers that
/// every gRPC call shares. The outer buvid is supplied by the caller (BiliService's cookie
/// jar), so gRPC and REST converge on the same device identity.
struct BiliRPCMetadata: Sendable {
  let installationID: String

  /// Fallback buvid derived from the local installation ID, used when the caller has not yet
  /// fetched a server-assigned buvid3 from the REST cookie jar.
  static func outerBuvid(_ id: String) -> String {
    let hash = Array(WBI.md5(id.replacingOccurrences(of: ":", with: "")))
    return "XY\(hash[2])\(hash[12])\(hash[22])" + String(hash)
  }

  /// Deterministic fingerprints derived from the installation ID. Kept at the official iOS
  /// length (32 hex chars) so the field renders like a real device fingerprint.
  private func stableFP(_ label: String) -> String {
    WBI.md5("\(installationID)|\(label)")
  }

  func build(
    _ snapshot: AuthSnapshot,
    outerBuvid: String? = nil,
    timestamp: Int64 = Int64(Date().timeIntervalSince1970)
  ) throws -> Metadata {
    var headers = Metadata()
    let token = snapshot.state == .appAuthorized ? snapshot.token : nil
    for (key, value) in snapshot.tokenHeaders { headers.addString(value, forKey: key) }

    // Coherent App identity for the gRPC channel only — no browser UA, no library name.
    headers.addString(BiliService.rpcUserAgent, forKey: "user-agent")

    // Prefer the server-assigned buvid3 (REST cookie jar) so REST and gRPC agree on the same
    // device identity. Fall back to the locally-derived value before the first finger/spi fetch.
    let buvid = (outerBuvid?.isEmpty == false) ? outerBuvid! : Self.outerBuvid(installationID)

    var device = Bilibili_Metadata_Device_Device()
    device.appID = 1
    device.mobiApp = "iphone"
    device.build = 80_200_100
    device.channel = "bilibili140"
    device.buvid = buvid
    device.platform = "iphone"
    device.brand = "Apple"
    device.model = "iPhone 14 Pro"
    device.osver = "16.6"
    // Stable, installation-derived fingerprints — same device across calls, different across installs.
    device.fpLocal = stableFP("fp_local")
    device.fpRemote = stableFP("fp_remote")
    device.fp = stableFP("fp")
    device.versionName = "8.2.1"
    device.guestID = stableFP("guest").prefix(32).description

    var metadata = Bilibili_Metadata_Metadata()
    metadata.accessKey = token?.accessToken ?? ""
    metadata.mobiApp = "iphone"
    metadata.build = 80_200_100
    metadata.channel = "bilibili140"
    metadata.buvid = buvid
    metadata.platform = "iphone"

    var fawkes = Bilibili_Metadata_Fawkes_FawkesReq()
    fawkes.appkey = "iphone"
    fawkes.env = "prod"

    var locale = Bilibili_Metadata_Locale_Locale()
    var ids = Bilibili_Metadata_Locale_LocaleIds()
    ids.language = "zh"
    ids.region = "CN"
    locale.cLocale = ids
    locale.sLocale = ids

    // A real iOS client on Wi-Fi reports WIFI with no carrier id; UNKNOWN is never emitted
    // by an official app, so keep it coherent with the App identity on this channel.
    var network = Bilibili_Metadata_Network_Network()
    network.type = .wifi

    func add<M: SwiftProtobuf.Message>(_ message: M, _ key: String) throws {
      headers.addBinary(Array(try message.serializedData()), forKey: key)
    }
    try add(device, "x-bili-device-bin")
    try add(fawkes, "x-bili-fawkes-req-bin")
    try add(locale, "x-bili-locale-bin")
    try add(metadata, "x-bili-metadata-bin")
    try add(network, "x-bili-network-bin")
    try add(Bilibili_Metadata_Restriction_Restriction(), "x-bili-restriction-bin")
    headers.addString("prod", forKey: "env")
    let mid = token?.mid ?? 0
    let key = Array("ad1va46a7lza".utf8)
    let eid =
      mid == 0
      ? ""
      : Data(String(mid).utf8.enumerated().map { $0.element ^ key[$0.offset % key.count] })
        .base64EncodedString().replacingOccurrences(of: "=", with: "")
    headers.addString(eid, forKey: "x-bili-aurora-eid")
    let random = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let trace =
      String(random.prefix(24))
      + [24, 16, 8].map { String(format: "%02x", (timestamp >> $0) & 255) }.joined()
      + String(random.suffix(2))
    headers.addString("\(trace):\(trace.suffix(16)):0:0", forKey: "x-bili-trace-id")
    headers.addString(buvid, forKey: "buvid")
    return headers
  }
}
