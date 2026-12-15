import CFNetwork
import Foundation
import Network

/// An upstream proxy used by the gRPC transport. Unlike URLSession, Network.framework does not
/// consult the system proxy settings, so the gRPC client reaches `grpc.biliapi.net` through a
/// local TCP relay that performs the HTTP CONNECT / SOCKS5 handshake with the configured proxy.
struct RPCProxyEndpoint: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case http
    case socks5
  }

  var kind: Kind
  var host: String
  var port: UInt16
  var username: String?
  var password: String?
}

enum RPCSystemProxy {
  /// The proxy the system would use for `https://<host>/`, honoring the system exceptions list.
  /// Returns nil when the system is configured to connect directly (or uses an unsupported PAC).
  static func endpoint(for host: String) -> RPCProxyEndpoint? {
    guard let url = URL(string: "https://\(host)/"),
      let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
      let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue()
        as? [[String: Any]]
    else { return nil }
    for proxy in proxies {
      guard let type = proxy[kCFProxyTypeKey as String] as? String else { continue }
      if type == kCFProxyTypeNone as String { return nil }
      guard let proxyHost = proxy[kCFProxyHostNameKey as String] as? String, !proxyHost.isEmpty,
        let portNumber = proxy[kCFProxyPortNumberKey as String] as? NSNumber,
        let port = UInt16(exactly: portNumber.intValue), port > 0
      else { continue }
      let username = (proxy[kCFProxyUsernameKey as String] as? String).flatMap {
        $0.isEmpty ? nil : $0
      }
      let password = proxy[kCFProxyPasswordKey as String] as? String
      if type == kCFProxyTypeHTTP as String || type == kCFProxyTypeHTTPS as String {
        return RPCProxyEndpoint(
          kind: .http, host: proxyHost, port: port, username: username, password: password)
      } else if type == kCFProxyTypeSOCKS as String {
        return RPCProxyEndpoint(
          kind: .socks5, host: proxyHost, port: port, username: username, password: password)
      }
    }
    return nil
  }
}

/// Listens on 127.0.0.1 and forwards each accepted connection through the upstream proxy to
/// `targetHost:targetPort`. The gRPC transport then connects to the local listener while keeping
/// the real host as its TLS SNI and HTTP/2 :authority.
final class RPCProxyRelay: @unchecked Sendable {
  private let endpoint: RPCProxyEndpoint
  private let targetHost: String
  private let targetPort: UInt16
  private let queue = DispatchQueue(label: "im.yufei.manping.rpc-proxy", qos: .userInitiated)
  private let lock = NSLock()
  private var listener: NWListener?
  private var sessions: [ObjectIdentifier: RPCProxySession] = [:]
  private var closed = false

  init(endpoint: RPCProxyEndpoint, targetHost: String, targetPort: UInt16) {
    self.endpoint = endpoint
    self.targetHost = targetHost
    self.targetPort = targetPort
  }

  deinit { stop() }

  func start() throws -> UInt16 {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    params.allowLocalEndpointReuse = true
    let l: NWListener
    do {
      l = try NWListener(using: params)
    } catch {
      throw BiliRPCError.unavailable
    }
    let ready = DispatchSemaphore(value: 0)
    let startup = RelayStartupState()
    l.stateUpdateHandler = { state in
      switch state {
      case .ready:
        if startup.markReady() { ready.signal() }
      case .failed(let error):
        startup.fail(error)
        ready.signal()
      default:
        break
      }
    }
    l.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    l.start(queue: queue)
    let timedOut = ready.wait(timeout: .now() + 3) == .timedOut
    let failure = startup.failure
    guard !timedOut, failure == nil, let port = l.port?.rawValue, port != 0 else {
      l.cancel()
      throw BiliRPCError.unavailable
    }
    lock.withLock {
      if closed {
        l.cancel()
      } else {
        listener = l
      }
    }
    guard !lock.withLock({ closed }) else { throw BiliRPCError.shutdown }
    return port
  }

  func stop() {
    let (l, active): (NWListener?, [RPCProxySession]) = lock.withLock {
      closed = true
      let snapshot = Array(sessions.values)
      sessions.removeAll()
      let listener = self.listener
      self.listener = nil
      return (listener, snapshot)
    }
    l?.cancel()
    active.forEach { $0.cancel() }
  }

  private func accept(_ client: NWConnection) {
    let session = RPCProxySession(
      client: client, endpoint: endpoint, targetHost: targetHost, targetPort: targetPort,
      queue: queue
    ) { [weak self] finished in
      self?.remove(finished)
    }
    lock.withLock {
      if closed {
        client.cancel()
      } else {
        sessions[ObjectIdentifier(session)] = session
      }
    }
    guard !lock.withLock({ closed }) else { return }
    session.start()
  }

  private func remove(_ session: RPCProxySession) {
    _ = lock.withLock { sessions.removeValue(forKey: ObjectIdentifier(session)) }
  }
}

private final class RelayStartupState: @unchecked Sendable {
  private let lock = NSLock()
  private var ready = false
  private var error: Error?

  var failure: Error? { lock.withLock { error } }

  /// True the first time only.
  func markReady() -> Bool {
    lock.withLock {
      defer { ready = true }
      return !ready
    }
  }

  func fail(_ value: Error) {
    lock.withLock { error = value }
  }
}

/// One client connection ⇄ upstream proxy connection.
private final class RPCProxySession: @unchecked Sendable {
  private let client: NWConnection
  private let remote: NWConnection
  private let endpoint: RPCProxyEndpoint
  private let targetHost: String
  private let targetPort: UInt16
  private let queue: DispatchQueue
  private let onFinish: @Sendable (RPCProxySession) -> Void
  private var remoteBuffer = Data()
  private var closed = false
  private var timeout: DispatchWorkItem?

  init(
    client: NWConnection, endpoint: RPCProxyEndpoint, targetHost: String, targetPort: UInt16,
    queue: DispatchQueue, onFinish: @escaping @Sendable (RPCProxySession) -> Void
  ) {
    self.client = client
    self.endpoint = endpoint
    self.targetHost = targetHost
    self.targetPort = targetPort
    self.queue = queue
    self.onFinish = onFinish
    let port = NWEndpoint.Port(rawValue: endpoint.port) ?? 9
    self.remote = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
  }

  func start() {
    client.stateUpdateHandler = { [weak self] state in
      if case .failed = state { self?.finish() }
    }
    client.start(queue: queue)
    remote.stateUpdateHandler = { [weak self] state in
      guard let self, !self.closed else { return }
      switch state {
      case .ready:
        self.beginHandshake()
      case .failed, .waiting:
        self.finish()
      default:
        break
      }
    }
    remote.start(queue: queue)
    let timeout = DispatchWorkItem { [weak self] in self?.finish() }
    self.timeout = timeout
    queue.asyncAfter(deadline: .now() + 20, execute: timeout)
  }

  func cancel() {
    queue.async { [weak self] in self?.finish() }
  }

  private func finish() {
    guard !closed else { return }
    closed = true
    timeout?.cancel()
    client.cancel()
    remote.cancel()
    onFinish(self)
  }

  // MARK: Handshake

  private func beginHandshake() {
    switch endpoint.kind {
    case .http: sendHTTPConnect()
    case .socks5: sendSOCKS5Greeting()
    }
  }

  private func sendHTTPConnect() {
    var request = "CONNECT \(targetHost):\(targetPort) HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\n"
    if let user = endpoint.username, !user.isEmpty {
      let password = endpoint.password ?? ""
      let credentials = Data("\(user):\(password)".utf8).base64EncodedString()
      request += "Proxy-Authorization: Basic \(credentials)\r\n"
    }
    request += "\r\n"
    remote.send(content: Data(request.utf8), completion: .contentProcessed { [weak self] error in
      guard let self, !self.closed else { return }
      if error != nil { self.finish(); return }
      self.readHTTPConnectResponse()
    })
  }

  private func readHTTPConnectResponse() {
    let terminator = Data("\r\n\r\n".utf8)
    guard let range = remoteBuffer.range(of: terminator) else {
      if remoteBuffer.count > 32 * 1024 { finish(); return }
      remote.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
        guard let self, !self.closed else { return }
        if let data, !data.isEmpty { self.remoteBuffer.append(data) }
        if error != nil || (done && self.remoteBuffer.range(of: terminator) == nil) {
          self.finish()
          return
        }
        self.readHTTPConnectResponse()
      }
      return
    }
    let header = String(decoding: remoteBuffer[remoteBuffer.startIndex..<range.lowerBound], as: UTF8.self)
    remoteBuffer.removeSubrange(remoteBuffer.startIndex..<range.upperBound)
    let statusLine = header.split(separator: "\r\n", maxSplits: 1).first ?? ""
    let fields = statusLine.split(separator: " ")
    guard fields.count >= 2, fields[0].hasPrefix("HTTP/"), fields[1] == "200" else {
      finish()
      return
    }
    upstreamReady()
  }

  private func sendSOCKS5Greeting() {
    let usesCredentials = endpoint.username?.isEmpty == false
    let methods: [UInt8] = usesCredentials ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
    remote.send(content: Data(methods), completion: .contentProcessed { [weak self] error in
      guard let self, !self.closed else { return }
      if error != nil { self.finish(); return }
      self.readRemote(exact: 2) { [weak self] reply in
        guard let self, !self.closed else { return }
        let bytes = [UInt8](reply)
        guard bytes.count == 2, bytes[0] == 0x05 else { self.finish(); return }
        switch bytes[1] {
        case 0x00: self.sendSOCKS5Connect()
        case 0x02: self.sendSOCKS5Authentication()
        default: self.finish()
        }
      }
    })
  }

  private func sendSOCKS5Authentication() {
    let user = endpoint.username ?? ""
    let password = endpoint.password ?? ""
    let userBytes = Array(user.utf8)
    let passwordBytes = Array(password.utf8)
    guard !userBytes.isEmpty, userBytes.count <= 255, passwordBytes.count <= 255 else {
      finish()
      return
    }
    var message: [UInt8] = [0x01, UInt8(userBytes.count)]
    message += userBytes
    message.append(UInt8(passwordBytes.count))
    message += passwordBytes
    remote.send(content: Data(message), completion: .contentProcessed { [weak self] error in
      guard let self, !self.closed else { return }
      if error != nil { self.finish(); return }
      self.readRemote(exact: 2) { [weak self] reply in
        guard let self, !self.closed else { return }
        let bytes = [UInt8](reply)
        guard bytes.count == 2, bytes[1] == 0x00 else { self.finish(); return }
        self.sendSOCKS5Connect()
      }
    })
  }

  private func sendSOCKS5Connect() {
    let hostBytes = Array(targetHost.utf8)
    guard !hostBytes.isEmpty, hostBytes.count <= 255 else {
      finish()
      return
    }
    var message: [UInt8] = [0x05, 0x01, 0x00, 0x03, UInt8(hostBytes.count)]
    message += hostBytes
    message.append(UInt8(targetPort >> 8))
    message.append(UInt8(targetPort & 0xFF))
    remote.send(content: Data(message), completion: .contentProcessed { [weak self] error in
      guard let self, !self.closed else { return }
      if error != nil { self.finish(); return }
      self.readRemote(exact: 4) { [weak self] header in
        guard let self, !self.closed else { return }
        let bytes = [UInt8](header)
        guard bytes.count == 4, bytes[0] == 0x05, bytes[1] == 0x00 else {
          self.finish()
          return
        }
        switch bytes[3] {
        case 0x01: self.finishSOCKS5Reply(addressLength: 4)
        case 0x04: self.finishSOCKS5Reply(addressLength: 16)
        case 0x03:
          self.readRemote(exact: 1) { [weak self] lengthByte in
            guard let self, !self.closed else { return }
            let length = Int([UInt8](lengthByte).first ?? 0)
            self.finishSOCKS5Reply(addressLength: length)
          }
        default:
          self.finish()
        }
      }
    })
  }

  private func finishSOCKS5Reply(addressLength: Int) {
    readRemote(exact: addressLength + 2) { [weak self] _ in
      guard let self, !self.closed else { return }
      self.upstreamReady()
    }
  }

  private func readRemote(exact count: Int, then: @escaping @Sendable (Data) -> Void) {
    if remoteBuffer.count >= count {
      let result = Data(remoteBuffer.prefix(count))
      remoteBuffer.removeFirst(count)
      then(result)
      return
    }
    remote.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      guard let self, !self.closed else { return }
      if let data, !data.isEmpty { self.remoteBuffer.append(data) }
      if error != nil || (done && self.remoteBuffer.count < count) {
        self.finish()
        return
      }
      self.readRemote(exact: count, then: then)
    }
  }

  // MARK: Forwarding

  private func upstreamReady() {
    timeout?.cancel()
    let leftover = remoteBuffer
    remoteBuffer = Data()
    if !leftover.isEmpty {
      client.send(content: leftover, completion: .contentProcessed { [weak self] error in
        guard let self, !self.closed else { return }
        if error != nil { self.finish(); return }
        self.beginPumps()
      })
    } else {
      beginPumps()
    }
  }

  private func beginPumps() {
    pump(from: client, to: remote)
    pump(from: remote, to: client)
  }

  private func pump(from source: NWConnection, to sink: NWConnection) {
    source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      guard let self, !self.closed else { return }
      if let data, !data.isEmpty {
        sink.send(content: data, completion: .contentProcessed { [weak self] sendError in
          guard let self, !self.closed else { return }
          if sendError != nil || done || error != nil {
            self.finish()
            return
          }
          self.pump(from: source, to: sink)
        })
      } else if done || error != nil {
        self.finish()
      } else {
        self.pump(from: source, to: sink)
      }
    }
  }
}
