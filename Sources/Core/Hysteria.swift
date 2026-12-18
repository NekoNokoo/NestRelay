import Foundation

struct Hysteria: Codable, Equatable {
  var password: String
  var pin: String

  private static var invalid: RelayError {
    RelayError(
      tr(
        "Проверьте параметры и отпечаток SHA-256 Hysteria 2",
        "Check Hysteria 2 parameters and SHA-256 certificate fingerprint"))
  }

  static func parse(_ link: String) throws -> Node {
    guard link.utf8.count < 16384, let uri = URLComponents(string: link),
      let scheme = uri.scheme?.lowercased(), ["hy2", "hysteria2"].contains(scheme),
      let password = uri.user, uri.password == nil, let host = uri.host,
      uri.rangeOfPort == nil || uri.port != nil, ["", "/"].contains(uri.path)
    else { throw invalid }
    var options = [String: String]()
    for item in uri.queryItems ?? [] {
      guard ["sni", "pinSHA256", "insecure"].contains(item.name), options[item.name] == nil,
        let value = item.value
      else { throw invalid }
      options[item.name] = value
    }
    guard options["insecure", default: "0"] == "0", let pin = options["pinSHA256"]
    else { throw invalid }
    let server = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let node = Node(
      name: uri.fragment ?? server, host: server, port: uri.port ?? 443,
      security: "tls", transport: "hysteria", sni: options["sni"] ?? server, fp: "",
      hysteria: Hysteria(password: password, pin: pin.lowercased()))
    try node.validate()
    return node
  }

  func link(_ node: Node) -> String {
    var uri = URLComponents()
    uri.scheme = "hysteria2"
    // URLComponents.user leaves ':' unescaped and splits the credential on reimport.
    uri.percentEncodedUser = password.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    uri.host = node.host.contains(":") ? "[\(node.host)]" : node.host
    uri.port = node.port
    uri.path = "/"
    uri.queryItems = [
      URLQueryItem(name: "sni", value: node.sni),
      URLQueryItem(name: "pinSHA256", value: pin),
    ]
    uri.fragment = node.name
    return uri.string ?? ""
  }

  private static func check(port: Int, password: String) throws {
    guard (1...65535).contains(port), (1...1024).contains(password.utf8.count),
      password.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw invalid }
  }

  func validate(_ node: Node) throws {
    try Self.check(port: node.port, password: password)
    guard node.transport == "hysteria", node.security == "tls",
      addressOK(node.host), addressOK(node.sni), pin.utf8.count == 64,
      pin.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      node.key.isEmpty, node.sid.isEmpty, node.flow.isEmpty, node.fp.isEmpty,
      node.alpn.isEmpty, node.spider.isEmpty, node.httpHost.isEmpty,
      node.path == "/", node.mode == "auto"
    else { throw Self.invalid }
  }

  func outbound(_ node: Node) throws -> JSON {
    try validate(node)
    let settings: JSON = ["version": 2, "address": node.host, "port": node.port]
    let stream: JSON = [
      "network": "hysteria", "security": "tls",
      "hysteriaSettings": ["version": 2, "auth": password] as JSON,
      "tlsSettings": ["serverName": node.sni, "alpn": ["h3"], "pinnedPeerCertSha256": pin] as JSON,
    ]
    return [
      "tag": node.tag, "protocol": "hysteria", "settings": settings, "streamSettings": stream,
    ]
  }

  static func server(port: Int, password: String, cert: String, key: String) throws -> Data {
    try check(port: port, password: password)
    let settings: JSON = ["version": 2, "users": [["auth": password]]]
    let stream: JSON = [
      "network": "hysteria", "security": "tls", "hysteriaSettings": ["version": 2],
      "tlsSettings": [
        "alpn": ["h3"], "certificates": [["certificateFile": cert, "keyFile": key]],
      ] as JSON,
    ]
    let inbound: JSON = [
      "port": port, "protocol": "hysteria", "settings": settings, "streamSettings": stream,
    ]
    let config: JSON = [
      "log": ["loglevel": "none"], "inbounds": [inbound], "outbounds": [["protocol": "freedom"]],
    ]
    return try JSONSerialization.data(withJSONObject: config, options: .sortedKeys)
  }
}
