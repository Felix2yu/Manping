import Foundation

/// View-only live route: the danmaku socket endpoint is the only live API call still needed.
public enum LiveRoute: String, Sendable {
  case danmuInfo

  public var path: String {
    switch self {
    case .danmuInfo: "/xlive/web-room/v1/index/getDanmuInfo"
    }
  }
  public var url: URL { URL(string: "https://api.live.bilibili.com" + path)! }
  public var signedQuery: Bool { self == .danmuInfo }
  public var queryFields: Set<String> {
    switch self {
    case .danmuInfo: ["id", "type", "web_location"]
    }
  }
  public var requiredFields: Set<String> {
    switch self {
    case .danmuInfo: ["id"]
    }
  }
  public func fields(_ input: [String: String], timestamp: Int64) throws -> (
    query: [String: String], body: [String: String]
  ) {
    guard Set(input.keys).isSubset(of: queryFields),
      requiredFields.allSatisfy({ !(input[$0] ?? "").isEmpty })
    else { throw BiliError.invalidResponse("Invalid live request fields") }
    var values = ["type": "0", "web_location": "444.8"]
    values.merge(input, uniquingKeysWith: { _, new in new })
    return (values, [:])
  }
}

/// JSON model keeps unknown business fields and exact Int64 values; LiveEnvelope retains raw bytes.
public enum LiveJSON: Sendable, Equatable, Codable {
  case null
  case bool(Bool)
  case integer(Int64)
  case number(Double)
  case string(String)
  case array([LiveJSON])
  case object([String: LiveJSON])
  public init(from decoder: Decoder) throws {
    let box = try decoder.singleValueContainer()
    if box.decodeNil() {
      self = .null
    } else if let value = try? box.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? box.decode(String.self) {
      self = .string(value)
    } else if let value = try? box.decode(Int64.self) {
      self = .integer(value)
    } else if let value = try? box.decode(Double.self) {
      self = .number(value)
    } else if let value = try? box.decode([LiveJSON].self) {
      self = .array(value)
    } else {
      self = .object(try box.decode([String: LiveJSON].self))
    }
  }
  public func encode(to encoder: Encoder) throws {
    var box = encoder.singleValueContainer()
    switch self {
    case .null: try box.encodeNil()
    case .bool(let x): try box.encode(x)
    case .integer(let x): try box.encode(x)
    case .number(let x): try box.encode(x)
    case .string(let x): try box.encode(x)
    case .array(let x): try box.encode(x)
    case .object(let x): try box.encode(x)
    }
  }
  public subscript(_ key: String) -> LiveJSON {
    if case .object(let x) = self { return x[key] ?? .null }
    return .null
  }
  public var array: [LiveJSON]? {
    if case .array(let x) = self { return x }
    return nil
  }
  public var string: String? {
    if case .string(let x) = self { return x }
    return nil
  }
  public var int64: Int64? {
    switch self {
    case .integer(let x): return x
    case .string(let x): return Int64(x)
    case .number(let x): return Int64(exactly: x)
    default: return nil
    }
  }
}
public struct LiveEnvelope: Sendable, Equatable, Decodable {
  public let code: Int
  public let message: String
  public let data: LiveJSON
  public let raw: Data
  public init(from decoder: Decoder) throws {
    let root = try LiveJSON(from: decoder)
    guard let code = root["code"].int64, let exact = Int(exactly: code) else {
      throw BiliError.invalidResponse("Missing live envelope code")
    }
    self.code = exact
    message = root["message"].string ?? root["msg"].string ?? ""
    data = root["data"]
    raw = Data()
  }
  private init(decoded: LiveEnvelope, raw: Data) {
    code = decoded.code
    message = decoded.message
    data = decoded.data
    self.raw = raw
  }
  public static func parse(_ raw: Data) throws -> LiveEnvelope {
    LiveEnvelope(decoded: try JSONDecoder().decode(Self.self, from: raw), raw: raw)
  }
  public func checkedData(for route: LiveRoute) throws -> LiveJSON {
    guard code == 0 else { throw BiliError.api(code, message) }
    return data
  }
}

/// Immutable request prepared with the captured identity; construction stays inside Core.
struct LivePreparedRequest: Sendable {
  let request: URLRequest
  let identity: AuthSnapshot
}
