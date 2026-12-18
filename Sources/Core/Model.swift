import CryptoKit
import Darwin
import Foundation

func tr(_ ru: String, _ en: String) -> String {
  RelayLanguage.isRussian ? ru : en
}

struct RelayError: LocalizedError {
  var errorDescription: String?
  init(_ text: String) { errorDescription = text }
}
func require(_ ok: Bool, _ message: String) throws {
  if !ok { throw RelayError(message) }
}
func addressOK(_ host: String) -> Bool {
  var ip = in6_addr()
  if inet_pton(AF_INET6, host, &ip) == 1 { return true }
  return host.count <= 253 && !host.isEmpty
    && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
      $0.count <= 63 && !$0.isEmpty && $0.first != "-" && $0.last != "-"
        && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
extension Data {
  var b64url: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
  init?(key: String) {
    self.init(
      base64Encoded: key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
        of: "_", with: "/") + "=")
    if count != 32 || b64url != key { return nil }
  }
}

struct LocalProxy: Codable, Equatable {
  var port: Int
  var kind = "socks"
  var password = UUID()
}

struct Client: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var user = UUID()
  var created = Date()
  var enabled = true
  var route = ""
  var proxy: LocalProxy?
  var email: String { id.uuidString + "@relay" }
}

struct Node: Codable, Identifiable, Equatable {
  var id = UUID()
  var name = ""
  var host = ""
  var port = 443
  var user = UUID()
  var security = "reality"
  var transport = "tcp"
  var sni = ""
  var key = ""
  var sid = ""
  var flow = ""
  var fp = "chrome"
  var path = "/"
  var httpHost = ""
  var mode = "auto"
  var alpn = ""
  var spider = ""
  var hysteria: Hysteria?
  var amnezia: String?
  var deployment: UUID?
  var verifiedAtInstall: Bool?
  var isUDP: Bool { hysteria != nil || amnezia != nil }
  var protocolName: String {
    amnezia != nil ? "AmneziaWG 3.1" : hysteria != nil ? "Hysteria 2" : "VLESS"
  }
  var tag: String { id.uuidString }

  static func parse(_ input: String) throws -> Node {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if ["hy2://", "hysteria2://"].contains(where: { value.lowercased().hasPrefix($0) }) {
      return try Hysteria.parse(value)
    }
    let bad = RelayError(tr("Некорректная ссылка VLESS", "Invalid VLESS URI"))
    guard value.utf8.count < 16384, let u = URLComponents(string: value),
      u.scheme?.lowercased() == "vless",
      let user = u.user.flatMap(UUID.init(uuidString:)), u.password == nil, let host = u.host,
      let port = u.port, ["", "/"].contains(u.path)
    else { throw bad }
    var q = [String: String]()
    for item in u.queryItems ?? [] {
      guard let v = item.value, q[item.name] == nil else { throw bad }
      q[item.name] = v
    }
    let known = Set([
      "encryption", "type", "security", "sni", "pbk", "sid", "fp", "flow", "path", "host", "mode",
      "alpn", "spx", "headerType",
    ])
    let extra = Set(q.keys).subtracting(known)
    try require(
      extra.isEmpty,
      tr("Не поддерживается: ", "Unsupported: ") + extra.sorted().joined(separator: ", "))
    try require(
      q["encryption", default: "none"] == "none" && q["headerType", default: "none"] == "none",
      "encryption / headerType")
    let server = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    var n = Node(name: u.fragment ?? server, host: server, port: port, user: user)
    n.security = q["security"] ?? ""
    n.transport = q["type"] == "raw" ? "tcp" : q["type"] ?? "tcp"
    n.sni = q["sni"] ?? server
    n.key = q["pbk"] ?? ""
    n.sid = q["sid"] ?? ""
    n.flow = q["flow"] ?? ""
    n.fp = q["fp"] ?? (n.security == "tls" ? "" : "chrome")
    n.path = q["path"] ?? "/"
    n.httpHost = q["host"] ?? ""
    n.mode = q["mode"] ?? "auto"
    n.alpn = q["alpn"] ?? ""
    n.spider = q["spx"] ?? ""
    try n.validate()
    return n
  }

  func validate() throws {
    if let amnezia {
      let endpoint = host.contains(":") ? "[\(host)]" : host
      try require(
        hysteria == nil && transport == "awg" && addressOK(host) && (1...65535).contains(port)
          && amnezia.utf8.count < 4096
          && amnezia.split(separator: "\n").filter { $0.hasPrefix("Endpoint") } == [
            "Endpoint = \(endpoint):\(port)"
          ], "AmneziaWG")
      return
    }
    if let hysteria { return try hysteria.validate(self) }
    try require(
      addressOK(host) && addressOK(sni) && (1...65535).contains(port),
      tr("Проверьте адрес, SNI и порт", "Check address, SNI and port"))
    try require(
      ["tcp", "xhttp"].contains(transport) && ["reality", "tls"].contains(security),
      tr(
        "Для VLESS выберите TCP или XHTTP и защиту REALITY или TLS",
        "For VLESS choose TCP or XHTTP and REALITY or TLS"))
    try require(
      flow.isEmpty || (flow == "xtls-rprx-vision" && transport == "tcp"),
      tr("Режим Vision доступен только для TCP", "Vision requires TCP"))
    try require(
      [
        "", "chrome", "firefox", "safari", "ios", "android", "edge", "360", "qq", "random",
        "randomized",
      ].contains(fp), tr("Проверьте отпечаток браузера", "Check browser fingerprint"))
    if security == "reality" {
      try require(
        Data(key: key) != nil && !fp.isEmpty && sid.count <= 16 && sid.count % 2 == 0
          && sid.allSatisfy({ $0.isHexDigit && $0.isASCII }) && alpn.isEmpty,
        tr(
          "Проверьте открытый ключ, короткий ID и параметры REALITY",
          "Check the public key, short ID and REALITY settings"))
      try require(
        spider.isEmpty || spider.hasPrefix("/"),
        tr("Путь SpiderX должен начинаться с /", "SpiderX path must start with /"))
    } else {
      try require(
        key.isEmpty && sid.isEmpty && spider.isEmpty
          && alpn.split(separator: ",").allSatisfy { ["h2", "http/1.1", "h3"].contains($0) },
        tr(
          "Проверьте ALPN и удалите параметры REALITY для TLS",
          "Check ALPN and remove REALITY settings for TLS"))
    }
    try require(
      ["auto", "packet-up", "stream-up", "stream-one"].contains(mode)
        && (transport == "xhttp" || (mode == "auto" && httpHost.isEmpty && path == "/"))
        && path.hasPrefix("/") && (httpHost.isEmpty || addressOK(httpHost))
        && (path + spider).rangeOfCharacter(from: .controlCharacters) == nil,
      tr("Проверьте домен, путь и режим XHTTP", "Check XHTTP host, path and mode"))
  }

  func link() -> String {
    if let amnezia { return amnezia }
    if let hysteria { return hysteria.link(self) }
    var u = URLComponents()
    u.scheme = "vless"
    u.user = user.uuidString.lowercased()
    u.host = host.contains(":") ? "[\(host)]" : host
    u.port = port
    var pairs = [
      ("encryption", "none"), ("security", security), ("type", transport), ("sni", sni), ("fp", fp),
      ("pbk", key), ("sid", sid), ("flow", flow), ("alpn", alpn), ("spx", spider),
    ]
    if transport == "xhttp" { pairs += [("path", path), ("host", httpHost), ("mode", mode)] }
    u.queryItems = pairs.filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
    u.percentEncodedQuery = u.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    u.fragment = name
    return u.string ?? ""
  }
}

struct Rule: Codable, Identifiable, Equatable {
  var id = UUID()
  var field = "domain"
  var value = ""
  var action = "block"
  var client: UUID?
}
struct Gateway: Codable, Equatable {
  var name = "Nest Relay"
  var host = "127.0.0.1"
  var listen = "0.0.0.0"
  var port = 8443
  var sni = "www.apple.com"
  var targetPort = 443
  var transport = "tcp"
  var path = "/relay"
  var privateKey = ""
  var publicKey = ""
  var sid = ""
  var clients = [Client]()
  var nodes = [Node]()
  var rules = [Rule]()
  var route = "block"
  var automatic: String?
  var regional: RegionalPolicy?
  var backups = [String]()
  var interval = 30
  var preventSleep = false

  static func create(engine: URL) throws -> Gateway {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = engine
    p.arguments = ["x25519"]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try p.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    let fields = output.split(separator: "\n").map {
      $0.split(separator: " ").last.map(String.init) ?? ""
    }
    guard p.terminationStatus == 0, fields.count >= 2, Data(key: fields[0]) != nil,
      Data(key: fields[1]) != nil
    else { throw RelayError("Xray · X25519") }
    var g = Gateway()
    g.privateKey = fields[0]
    g.publicKey = fields[1]
    g.sid = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    return g
  }
  func profile(_ c: Client) -> Node {
    Node(
      name: c.name, host: host, port: port, user: c.user, transport: transport, sni: sni,
      key: publicKey, sid: sid,
      flow: transport == "tcp" ? "xtls-rprx-vision" : "", path: transport == "tcp" ? "/" : path)
  }
  func link(_ c: Client) throws -> String {
    let node = profile(c)
    try node.validate()
    return node.link()
  }
  func title(_ tag: String) -> String {
    switch tag {
    case "direct": return tr("Напрямую с Mac", "Direct via Mac")
    case "block": return tr("Блокировать", "Block")
    case "": return tr("Основной маршрут", "Default route")
    default: return nodes.first { $0.tag == tag }?.name ?? "?"
    }
  }
}
