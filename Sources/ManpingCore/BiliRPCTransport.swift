import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2TransportServices
import GRPCProtobuf
import SwiftProtobuf

public enum BiliRPCError: LocalizedError, Sendable, Equatable {
  case needsLogin, authenticationFailure, permissionDenied, unavailable, deadlineExceeded
  case serverStatus(Int)
  case invalidPayload(String)
  case invalidArgument, resourceLimit, shutdown

  public var errorDescription: String? {
    switch self {
    case .needsLogin: return "需要登录账号。"
    case .authenticationFailure: return "登录状态已失效，请重新登录。"
    case .permissionDenied: return "当前账号没有权限执行此操作。"
    case .unavailable: return "无法连接哔哩哔哩，请检查网络或代理后重试。"
    case .deadlineExceeded: return "请求超时，请重试。"
    case .serverStatus(let code): return "哔哩哔哩暂时无法响应（\(code)），请稍后重试。"
    case .invalidPayload: return "服务器返回的数据无法解析。"
    case .invalidArgument: return "请求参数无效。"
    case .resourceLimit: return "请求过于频繁，请稍后重试。"
    case .shutdown: return "连接已关闭。"
    }
  }

  static func sanitized(_ error: any Error) -> any Error {
    if error is CancellationError || Task.isCancelled { return CancellationError() }
    if let error = error as? BiliRPCError { return error }
    if let error = error as? RPCError {
      switch error.code {
      case .unauthenticated: return BiliRPCError.needsLogin
      case .permissionDenied: return BiliRPCError.permissionDenied
      case .unavailable: return BiliRPCError.unavailable
      case .deadlineExceeded: return BiliRPCError.deadlineExceeded
      case .resourceExhausted: return BiliRPCError.resourceLimit
      case .cancelled: return CancellationError()
      default: return BiliRPCError.serverStatus(error.code.rawValue)
      }
    }
    if let error = error as? AuthFailure {
      if case .needsLogin = error { return BiliRPCError.needsLogin }
      return BiliRPCError.authenticationFailure
    }
    // Never expose server messages, metadata, or an underlying error carrying credentials.
    return BiliRPCError.unavailable
  }
}

public protocol BiliRPCTransport: Sendable {
  func unary<Request: SwiftProtobuf.Message, Response: SwiftProtobuf.Message>(
    _ request: Request, response: Response.Type, descriptor: MethodDescriptor, metadata: Metadata
  ) async throws -> Response
  func shutdown(grace: Duration) async
}

// Owns a single shared HTTP/2 connection pool. Individual RPC cancellation only cancels its stream.
public actor NativeBiliRPCTransport: BiliRPCTransport {
  public static let host = "grpc.biliapi.net"
  private let client: GRPCClient<HTTP2ClientTransport.TransportServices>
  private var connections: Task<Void, Error>?
  private var calls: [UUID: @Sendable () -> Void] = [:]
  private var stopping: Task<Void, Never>?
  private var closed = false
  private let maxConcurrentCalls: Int
  private let relay: RPCProxyRelay?

  public init(maxConcurrentCalls: Int = 16) throws {
    guard (1...64).contains(maxConcurrentCalls) else { throw BiliRPCError.invalidArgument }
    self.maxConcurrentCalls = maxConcurrentCalls
    // Network.framework does not use the system proxy. When one is configured, tunnel gRPC
    // through it: the local relay connects to the real host through the proxy, while the gRPC
    // client still sends the real host as its TLS SNI and :authority.
    var relay: RPCProxyRelay?
    var config = HTTP2ClientTransport.TransportServices.Config.defaults {
      $0.compression.enabledAlgorithms = [.gzip, .deflate]
    }
    let target: any ResolvableTarget
    if let endpoint = RPCSystemProxy.endpoint(for: Self.host) {
      do {
        let proxyRelay = RPCProxyRelay(
          endpoint: endpoint, targetHost: Self.host, targetPort: 443)
        let port = try proxyRelay.start()
        relay = proxyRelay
        target = ResolvableTargets.IPv4.ipv4(address: "127.0.0.1", port: Int(port))
        config.http2.authority = Self.host
      } catch {
        throw BiliRPCError.sanitized(error)
      }
    } else {
      target = ResolvableTargets.DNS(host: Self.host, port: 443)
    }
    do {
      let transport = try HTTP2ClientTransport.TransportServices(
        target: target, transportSecurity: .tls, config: config)
      client = GRPCClient(transport: transport)
      self.relay = relay
    } catch {
      relay?.stop()
      throw BiliRPCError.sanitized(error)
    }
  }

  // Test injection retains the exact production NIOTS pipeline without opening a remote connection.
  init(client: GRPCClient<HTTP2ClientTransport.TransportServices>, maxConcurrentCalls: Int = 16) {
    self.client = client
    self.maxConcurrentCalls = maxConcurrentCalls
    self.relay = nil
  }

  public func unary<Request: SwiftProtobuf.Message, Response: SwiftProtobuf.Message>(
    _ request: Request, response: Response.Type, descriptor: MethodDescriptor, metadata: Metadata
  ) async throws -> Response {
    try Task.checkCancellation()
    guard !closed else { throw BiliRPCError.shutdown }
    guard calls.count < maxConcurrentCalls else { throw BiliRPCError.resourceLimit }
    // Reject locally before opening a stream; the library also enforces this limit on the wire.
    guard try request.serializedData().count <= 1024 * 1024 else {
      throw BiliRPCError.resourceLimit
    }
    let client = self.client
    if connections == nil { connections = Task { try await client.runConnections() } }
    let id = UUID()
    let task = Task {
      try Task.checkCancellation()
      var options = CallOptions.defaults
      options.timeout = .seconds(20)
      options.maxRequestMessageBytes = 1024 * 1024
      options.maxResponseMessageBytes = 8 * 1024 * 1024
      return try await client.unary(
        request: ClientRequest(message: request, metadata: metadata), descriptor: descriptor,
        serializer: ProtobufSerializer<Request>(), deserializer: ProtobufDeserializer<Response>(),
        options: options
      ) { response in
        // ClientResponse.message checks final grpc-status, including trailers after a message.
        try response.message
      }
    }
    calls[id] = { task.cancel() }
    defer { calls.removeValue(forKey: id) }
    do {
      return try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
    } catch { throw BiliRPCError.sanitized(error) }
  }

  public func shutdown(grace: Duration = .seconds(2)) async {
    // Closing a view or deinit may cancel its task; connections still need a bounded graceful stop.
    await withTaskCancellationShield {
      if let stopping {
        await stopping.value
        return
      }
      guard !closed else { return }
      closed = true
      relay?.stop()
      client.beginGracefulShutdown()
      guard let connections else { return }
      let cancelCalls = Array(calls.values)
      // Clamp caller-provided grace to keep shutdown bounded, even during a broken peer connection.
      let deadline = min(max(grace, .zero), .seconds(5))
      let stopping = Task {
        let timer = Task {
          do { try await Task.sleep(for: deadline) } catch { return }
          for cancel in cancelCalls { cancel() }
          connections.cancel()
        }
        _ = await connections.result
        timer.cancel()
      }
      self.stopping = stopping
      await stopping.value
    }
  }

  deinit {
    relay?.stop()
    connections?.cancel()
    client.beginGracefulShutdown()
    for cancel in calls.values { cancel() }
  }
}

// Routes are pinned to BiliApis.cs at 22fdf8ca, including its show.v1/schema namespace difference.
enum BiliRPCMethod: String, CaseIterable, Sendable {
  case mainList = "bilibili.main.community.reply.v1.Reply/MainList"
  case detailList = "bilibili.main.community.reply.v1.Reply/DetailList"
  case dynAll = "bilibili.app.dynamic.v2.Dynamic/DynAll"
  case dynVideo = "bilibili.app.dynamic.v2.Dynamic/DynVideo"
  case dynAllPersonal = "bilibili.app.dynamic.v2.Dynamic/DynAllPersonal"
  case dynVideoPersonal = "bilibili.app.dynamic.v2.Dynamic/DynVideoPersonal"
  case dynSpace = "bilibili.app.dynamic.v2.Dynamic/DynSpace"
  case history = "bilibili.app.interface.v1.History/CursorV2"
  case popular = "bilibili.app.show.v1.Popular/Index"
  case rank = "bilibili.app.show.v1.Rank/RankRegion"
  var descriptor: MethodDescriptor {
    let parts = rawValue.split(separator: "/", maxSplits: 1)
    return MethodDescriptor(
      fullyQualifiedService: String(parts[0]), method: String(parts[1]), type: .unary)
  }
}
