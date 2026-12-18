import CryptoKit
import Darwin
import Foundation
import Network
import Security

private enum MobileFailure: Error { case configuration, certificate, interface, request }

struct MobileConfig: Codable, Equatable {
  var address: String
  var prefix: Int
  var port: Int
  var host: String
  var identity: String

  fileprivate var authority: String { host.lowercased() + (port == 443 ? "" : ":\(port)") }
  var origin: String { "https://" + authority }

  private func number(_ text: String) -> UInt32? {
    var value = in_addr()
    guard !text.contains("\0"), inet_pton(AF_INET, text, &value) == 1 else { return nil }
    return UInt32(bigEndian: value.s_addr)
  }

  func allows(_ peer: String) -> Bool {
    guard (1...32).contains(prefix), let base = number(address), let remote = number(peer)
    else { return false }
    return (base ^ remote) >> (32 - prefix) == 0
  }

  func validate() throws {
    guard let base = number(address),
      prefix >= 8 && base >> 24 == 10 || prefix >= 12 && base >> 20 == 0xac1
        || prefix >= 16 && base >> 16 == 0xc0a8 || prefix >= 10 && base >> 22 == 0x191,
      prefix <= 32, (1...65535).contains(port),
      identity.count == 64, identity.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      host.utf8.count <= 253,
      host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
          && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
      })
    else { throw MobileFailure.configuration }
  }

  fileprivate func localAddress() throws -> IPv4Address {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { throw MobileFailure.interface }
    defer { freeifaddrs(head) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = head
    var match: IPv4Address?
    while let item = cursor?.pointee {
      cursor = item.ifa_next
      guard item.ifa_flags & UInt32(IFF_UP) != 0, let addr = item.ifa_addr,
        addr.pointee.sa_family == AF_INET
      else { continue }
      let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
      }
      guard ip == number(address) else { continue }
      guard match == nil, let scoped = IPv4Address(address + "%" + String(cString: item.ifa_name)),
        scoped.interface != nil
      else { throw MobileFailure.interface }
      match = scoped
    }
    guard let match else { throw MobileFailure.interface }
    return match
  }

  fileprivate static func credentials() -> [String: (SecIdentity, SecCertificate)] {
    let query: [CFString: Any] = [
      kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true,
    ]
    var items: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
      let identities = items as? [SecIdentity]
    else { return [:] }
    var result = [String: (SecIdentity, SecCertificate)]()
    for item in identities {
      var cert: SecCertificate?
      guard SecIdentityCopyCertificate(item, &cert) == errSecSuccess, let cert else { continue }
      let digest = SHA256.hash(data: SecCertificateCopyData(cert) as Data)
      result[digest.map { String(format: "%02x", $0) }.joined()] = (item, cert)
    }
    return result
  }

  static func identities() -> [String: String] {
    credentials().mapValues { SecCertificateCopySubjectSummary($0.1) as String? ?? "TLS" }
  }
}

struct MobileRequest {
  let method: String
  let path: String
  let headers: [String: String]
  let body: Data

  static func parse(_ data: Data, _ config: MobileConfig) throws -> Self? {
    let invalid = MobileFailure.request
    guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
      if data.count > 8192 { throw invalid }
      return nil
    }
    guard end.upperBound <= 8192,
      let head = String(data: data[..<end.lowerBound], encoding: .ascii)
    else { throw invalid }
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines[0].components(separatedBy: " ")
    guard lines.count <= 64, parts.count == 3, ["GET", "POST"].contains(parts[0]),
      parts[1].hasPrefix("/"), parts[1].utf8.allSatisfy({ (33...126).contains($0) }),
      parts[2] == "HTTP/1.1"
    else { throw invalid }
    var fields = [String: String]()
    for line in lines.dropFirst() {
      guard let separator = line.firstIndex(of: ":") else { throw invalid }
      let name = line[..<separator].lowercased()
      let value = line[line.index(after: separator)...]
      guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
        value.utf8.allSatisfy({ (32...126).contains($0) }), fields[name] == nil
      else { throw invalid }
      fields[name] = value.trimmingCharacters(in: .whitespaces)
    }
    let length = fields["content-length"] ?? "0"
    guard fields["host"]?.lowercased() == config.authority,
      fields["origin"] == config.origin || (parts[0] == "GET" && fields["origin"] == nil),
      fields["transfer-encoding"] == nil, fields["expect"] == nil,
      length.allSatisfy({ $0.isNumber }), let size = Int(length), size <= 8192,
      parts[0] == "POST" || size == 0
    else { throw invalid }
    let body = data[end.upperBound...]
    guard body.count <= size else { throw invalid }
    guard body.count == size else { return nil }
    return Self(method: parts[0], path: parts[1], headers: fields, body: Data(body))
  }
}

final class MobileTransport {
  typealias Handler = (String, String, [String: String], Data) -> (Int, [String: String], Data)
  private let config: MobileConfig
  private let handler: Handler
  private let listener: NWListener
  private let local: IPv4Address
  private let queue = DispatchQueue(label: "relay.mobile.https")
  private let lock = NSLock()
  private var state = "starting"
  var status: String { lock.withLock { state } }
  private var connections = [ObjectIdentifier: NWConnection]()
  private var window = DispatchTime.now()
  private var requests = 0

  convenience init(config: MobileConfig, handler: @escaping Handler) throws {
    try config.validate()
    guard let (identity, _) = MobileConfig.credentials()[config.identity.lowercased()]
    else { throw MobileFailure.certificate }
    try self.init(config: config, identity: identity, handler: handler)
  }

  convenience init(loopbackPort: Int, identity: SecIdentity, handler: @escaping Handler) throws {
    let config = MobileConfig(
      address: "127.0.0.1", prefix: 32, port: loopbackPort, host: "localhost", identity: "")
    try self.init(config: config, identity: identity, handler: handler)
  }

  private init(config: MobileConfig, identity: SecIdentity, handler: @escaping Handler) throws {
    self.config = config
    self.handler = handler
    local = try config.localAddress()
    var certificate: SecCertificate?
    var trust: SecTrust?
    let policy = SecPolicyCreateSSL(true, config.host as CFString)
    // The selected leaf is pinned locally. Phone trust is evaluated independently.
    guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
      SecTrustCreateWithCertificates(certificate, policy, &trust) == errSecSuccess, let trust,
      SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
      SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil), let credential = sec_identity_create(identity)
    else { throw MobileFailure.certificate }
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, credential)
    let params = NWParameters(tls: tls)
    guard let port = NWEndpoint.Port(String(config.port)), config.port > 0
    else { throw MobileFailure.configuration }
    params.requiredInterface = local.interface
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(local), port: port)
    listener = try NWListener(using: params)
    listener.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready: lock.withLock { self.state = "ready" }
      case .failed, .waiting: shutdown()
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else {
        connection.cancel()
        return
      }
      accept(connection)
    }
    listener.start(queue: queue)
    monitor()
  }

  private func monitor() {
    queue.asyncAfter(deadline: .now() + 2) { [weak self] in
      guard let self, status != "failed" else { return }
      guard (try? config.localAddress()) == local else {
        shutdown()
        return
      }
      monitor()
    }
  }

  func stop() { queue.async { self.shutdown() } }

  private func shutdown() {
    lock.withLock { state = "failed" }
    listener.stateUpdateHandler = nil
    listener.cancel()
    for connection in connections.values { connection.cancel() }
    connections.removeAll()
  }

  deinit { shutdown() }

  private func accept(_ connection: NWConnection) {
    if DispatchTime.now() >= window + 1 {
      window = .now()
      requests = 0
    }
    guard status == "ready", connections.count < 16, requests < 32,
      case .hostPort(.ipv4(let peer), _) = connection.endpoint,
      config.allows(peer.rawValue.map(String.init).joined(separator: ".")),
      (try? config.localAddress()) == local
    else {
      connection.cancel()
      return
    }
    requests += 1
    let id = ObjectIdentifier(connection)
    connections[id] = connection
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled: self?.connections.removeValue(forKey: id)?.cancel()
      default: break
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
    receive(connection, buffer: Data())
  }

  private func receive(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
      [weak self] data, _, complete, error in
      guard let self, error == nil, let data, !data.isEmpty, status == "ready"
      else {
        connection.cancel()
        return
      }
      let input = buffer + data
      do {
        guard let request = try MobileRequest.parse(input, config) else {
          if complete { connection.cancel() } else { receive(connection, buffer: input) }
          return
        }
        guard (try? config.localAddress()) == local else {
          shutdown()
          return
        }
        send(handler(request.method, request.path, request.headers, request.body), to: connection)
      } catch {
        send((400, [:], Data()), to: connection)
      }
    }
  }

  private func send(_ reply: (Int, [String: String], Data), to connection: NWConnection) {
    let (code, headers, body) = reply
    var head = "HTTP/1.1 \(code) \(code < 400 ? "OK" : "Error")\r\n"
    head += "Connection: close\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
    head +=
      "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n"
    for (name, value) in headers {
      guard
        !["connection", "content-length", "cache-control", "transfer-encoding"].contains(
          name.lowercased()),
        (name + value).utf8.allSatisfy({ (32...126).contains($0) })
      else { continue }
      head += "\(name): \(value)\r\n"
    }
    connection.send(
      content: Data((head + "\r\n").utf8) + body,
      completion: .contentProcessed { _ in connection.cancel() })
  }
}
