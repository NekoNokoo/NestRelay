import CryptoKit
import Foundation

typealias JSON = [String: Any]

extension Node {
  func outbound(bridge: AWGBridge? = nil) throws -> JSON {
    try validate()
    if amnezia != nil {
      guard let bridge, bridge.alive else { throw RelayError("RelayAWG") }
      return bridge.outbound(tag: tag)
    }
    if let hysteria { return try hysteria.outbound(self) }
    var tls: JSON = ["serverName": sni]
    if !fp.isEmpty { tls["fingerprint"] = fp }
    if security == "reality" {
      tls["password"] = key
      tls["shortId"] = sid
      if !spider.isEmpty { tls["spiderX"] = spider }
    }
    if !alpn.isEmpty { tls["alpn"] = alpn.components(separatedBy: ",") }
    var stream: JSON = ["network": transport, "security": security, security + "Settings": tls]
    if transport == "xhttp" {
      stream["xhttpSettings"] = ["path": path, "host": httpHost, "mode": mode]
    }
    let client: JSON = ["id": user.uuidString, "encryption": "none", "flow": flow]
    let next: JSON = ["address": host, "port": port, "users": [client]]
    return [
      "tag": tag, "protocol": "vless", "settings": ["vnext": [next]], "streamSettings": stream,
    ]
  }
}

extension Gateway {
  func config(root: URL? = nil, bridges: [UUID: AWGBridge] = [:],
              probe: ExitCheck.Proxy? = nil) throws -> Data {
    try require(
      !clients.isEmpty && ["127.0.0.1", "0.0.0.0", "::"].contains(listen)
        && (1...65535).contains(targetPort),
      tr(
        "Добавьте клиента и проверьте адрес прослушивания",
        "Add a client and check the bind address"))
    try require(
      Set(clients.map(\.user)).count == clients.count
        && Set(clients.map(\.id)).count == clients.count
        && Set(nodes.map(\.id)).count == nodes.count && Set(rules.map(\.id)).count == rules.count,
      tr("Повторяется идентификатор устройства или сервера", "Duplicate ID"))
    guard let raw = Data(key: privateKey),
      try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw).publicKey.rawRepresentation
        .b64url == publicKey, !sid.isEmpty
    else {
      throw RelayError(
        tr("Проверьте пару ключей X25519 и короткий ID", "Check the X25519 key pair and short ID"))
    }
    if automatic != nil {
      try require(
        !autoCandidates.isEmpty && backups.isEmpty
          && (route == "block" || autoCandidates.contains { $0.tag == route }),
        tr("Проверьте выбор VPS в авторежиме", "Check automatic VPS selection"))
    }
    let available = Set(nodes.map(\.tag))
    try require(
      backups.isEmpty
        || (available.contains(route) && Set(backups).isSubset(of: available)
          && !backups.contains(route) && Set(backups).count == backups.count
          && (5...3600).contains(interval)),
      tr("Проверьте резервные серверы и интервал проверки", "Failover"))
    try require(
      backups.isEmpty || !nodes.contains { $0.isUDP && ([route] + backups).contains($0.tag) },
      tr("TCP-резервирование доступно только для VLESS", "TCP failover requires VLESS nodes"))
    for c in clients { try profile(c).validate() }
    let destinations = Set(
      [route] + clients.map(\.route).filter { !$0.isEmpty } + rules.map(\.action))
    try require(
      destinations.isSubset(of: available.union(["block", "direct"])),
      tr("Маршрут ссылается на отсутствующий узел", "Route references a missing node"))
    var out: [JSON] = [["tag": "block", "protocol": "blackhole"]]
    if regional != nil || destinations.contains("direct") {
      out.append(["tag": "direct", "protocol": "freedom"])
    }
    for n in nodes {
      try require(
        n.port != port || ![host, "localhost", "127.0.0.1", "::1"].contains(n.host),
        tr("Циклический маршрут", "Routing loop"))
      if n.amnezia != nil {
        try n.validate()
        if !destinations.contains(n.tag) { continue }
        if root == nil && bridges[n.id] == nil {
          // A draft may be validated offline. It cannot dial without a live adapter.
          out.append(["tag": n.tag, "protocol": "blackhole"])
          continue
        }
      }
      out.append(try n.outbound(bridge: bridges[n.id]))
    }
    let users: [JSON] = clients.filter(\.enabled).map {
      ["id": $0.user.uuidString, "email": $0.email, "flow": profile($0).flow, "level": 0]
    }
    let reality: JSON = [
      "target": "\(sni):\(targetPort)", "serverNames": [sni], "privateKey": privateKey,
      "shortIds": [sid],
    ]
    var stream: JSON = ["network": transport, "security": "reality", "realitySettings": reality]
    if transport == "xhttp" { stream["xhttpSettings"] = ["path": path] }
    let inbound: JSON = [
      "tag": "entry", "listen": listen, "port": port, "protocol": "vless",
      "settings": ["clients": users, "decryption": "none"] as JSON, "streamSettings": stream,
      "sniffing": ["enabled": true, "routeOnly": true, "destOverride": ["http", "tls", "quic"]]
        as JSON,
    ]
    var entries = [inbound]
    var local = [UUID: String]()
    var ports: Set<Int> = [port]
    for c in clients where c.enabled {
      guard let proxy = c.proxy else { continue }
      try require(
        ["http", "socks"].contains(proxy.kind) && (1024...65535).contains(proxy.port)
          && ports.insert(proxy.port).inserted,
        tr("Выберите отдельный порт прокси 1024–65535", "Choose a unique proxy port 1024–65535"))
      let tag = "local-" + c.id.uuidString
      let account = ["user": "relay", "pass": proxy.password.uuidString]
      var settings: JSON = ["accounts": [account]]
      if proxy.kind == "socks" {
        settings["auth"] = "password"
        settings["udp"] = false
      }
      var entry: JSON = [
        "tag": tag, "protocol": proxy.kind, "listen": "127.0.0.1", "port": proxy.port,
        "settings": settings,
      ]
      entry["sniffing"] = inbound["sniffing"]
      entries.append(entry)
      local[c.id] = tag
    }
    var routing = [JSON]()
    // A phone-initiated manual switch must reach its target via this engine.
    // Never allow user rules or a direct exception to answer this probe.
    if let probe {
      guard available.contains(route), !ports.contains(probe.port) else { throw POSIXError(.EINVAL) }
      let account = ["user": probe.user, "pass": probe.password]
      entries.append([
        "tag": "exit-check", "listen": "127.0.0.1", "port": probe.port, "protocol": "socks",
        "settings": ["auth": "password", "accounts": [account], "udp": false] as JSON,
      ])
      routing.append([
        "type": "field", "inboundTag": ["exit-check"], "domain": ["full:api64.ipify.org"],
        "port": "443", "network": "tcp", "outboundTag": route,
      ])
      routing.append(["type": "field", "inboundTag": ["exit-check"], "outboundTag": "block"])
    }
    for rule in rules {
      var json = try rule.json(clients: clients)
      routing.append(json)
      if let id = rule.client, let tag = local[id] {
        json["user"] = nil
        json["inboundTag"] = [tag]
        routing.append(json)
      }
    }
    if let regional {
      var group: JSON = [
        "type": "field", "domain": try regional.domains().map { "domain:" + $0 },
        "outboundTag": "direct",
      ]
      if let id = regional.client {
        guard let client = clients.first(where: { $0.id == id }) else {
          throw RelayError(tr("Выберите существующее устройство для сервисов РФ", "RU · client"))
        }
        group["user"] = [client.email]
        routing.append(group)
        if let tag = local[id] {
          group["user"] = nil
          group["inboundTag"] = [tag]
          routing.append(group)
        }
      } else {
        routing.append(group)
      }
    }
    for c in clients where c.enabled && !c.route.isEmpty {
      routing.append(["type": "field", "user": [c.email], "outboundTag": c.route])
      if let tag = local[c.id] {
        routing.append(["type": "field", "inboundTag": [tag], "outboundTag": c.route])
      }
    }
    routing.append([
      "type": "field", "inboundTag": ["entry"] + Array(local.values), "outboundTag": route,
    ])
    var config: JSON = [
      "log": ["loglevel": "none"], "inbounds": entries, "outbounds": out,
      "routing": ["domainStrategy": "AsIs", "rules": routing] as JSON,
    ]
    if let root {
      let path = root.appendingPathComponent("stats.sock").path
      try require(
        path.utf8.count < 104,
        tr("Путь к сокету службы слишком длинный", "Unix socket path too long"))
      config["api"] = ["tag": "relay-stats", "listen": path, "services": ["StatsService"]] as JSON
      config["stats"] = JSON()
      config["policy"] =
        [
          "levels": ["0": ["statsUserUplink": true, "statsUserDownlink": true]],
          "system": ["statsOutboundUplink": true, "statsOutboundDownlink": true],
        ] as JSON
    }
    return try JSONSerialization.data(withJSONObject: config, options: .sortedKeys)
  }
}
func ruleKind(_ field: String) -> String {
  switch field {
  case "domain": return tr("Домен", "Domain")
  case "ip": return "IP / CIDR"
  case "geoip": return "GeoIP"
  case "geosite": return "GeoSite"
  case "protocol": return tr("Протокол", "Protocol")
  default: return tr("Порт", "Port")
  }
}

extension Rule {
  func json(clients: [Client]) throws -> JSON {
    var r: JSON = ["type": "field", "outboundTag": action]
    if let client {
      guard let c = clients.first(where: { $0.id == client }) else {
        throw RelayError(tr("В правиле выбрано удалённое устройство", "Rule · client"))
      }
      r["user"] = [c.email]
    }
    let bad = RelayError(tr("Проверьте правило", "Check rule") + " · " + ruleKind(field))
    guard !value.isEmpty && value.count < 256 else { throw bad }
    switch field {
    case "domain":
      guard addressOK(value) else { throw bad }
      r["domain"] = ["domain:" + value]
    case "ip":
      let pair = value.components(separatedBy: "/")
      var a = in_addr()
      var b = in6_addr()
      let v4 = inet_pton(AF_INET, pair[0], &a) == 1
      guard v4 || inet_pton(AF_INET6, pair[0], &b) == 1,
        pair.count == 1 || (pair.count == 2 && (0...(v4 ? 32 : 128)).contains(Int(pair[1]) ?? -1))
      else { throw bad }
      r["ip"] = [value]
    case "geoip", "geosite":
      guard value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
      else { throw bad }
      r[field == "geoip" ? "ip" : "domain"] = [field + ":" + value]
    case "protocol":
      guard ["http", "tls", "quic", "bittorrent"].contains(value) else { throw bad }
      r[field] = [value]
    case "port":
      guard let port = Int(value), (1...65535).contains(port) else { throw bad }
      r[field] = String(port)
    default: throw bad
    }
    return r
  }
}
