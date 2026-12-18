import Darwin
import Foundation

enum RoutePrediction: Equatable {
  case rule(Int, String)
  case unknown(Int)
  case client(String)
  case regional(String)
  case fallback(String)
}

private func addressBytes(_ text: String) -> [UInt8]? {
  var ipv4 = in_addr()
  var ipv6 = in6_addr()
  if inet_pton(AF_INET, text, &ipv4) == 1 { return withUnsafeBytes(of: ipv4) { Array($0) } }
  if inet_pton(AF_INET6, text, &ipv6) == 1 { return withUnsafeBytes(of: ipv6) { Array($0) } }
  return nil
}

private func containsAddress(_ cidr: String, _ address: [UInt8]) -> Bool {
  let parts = cidr.components(separatedBy: "/")
  guard let network = addressBytes(parts[0]), network.count == address.count else { return false }
  let prefix = parts.count == 2 ? Int(parts[1]) ?? -1 : network.count * 8
  guard (0...network.count * 8).contains(prefix) else { return false }
  return (0..<prefix).allSatisfy { bit in
    (network[bit / 8] ^ address[bit / 8]) & (128 >> (bit % 8)) == 0
  }
}

private struct RouteTemplate: Codable {
  let automaticNode: String?
  let route: String
  let backups: [String]
  let interval: Int
  let bindings: [String: String]
  let rules: [Rule]
  let regional: RegionalPolicy?
}

extension Gateway {
  // Only stable object references, never the VLESS credentials or gateway keys.
  func routeTemplate() throws -> Data {
    var bindings = [String: String]()
    for client in clients { bindings[client.id.uuidString] = client.route }
    return try JSONEncoder().encode(
      RouteTemplate(
        automaticNode: automatic == "*" ? "*" : autoCandidates.first?.tag,
        route: route, backups: backups, interval: interval,
        bindings: bindings, rules: rules, regional: regional))
  }

  func applyingRouteTemplate(_ data: Data) throws -> Gateway {
    let bad = RelayError(tr("Проверьте шаблон маршрута", "Check route template"))
    guard data.count <= 1_048_576 else { throw bad }
    let template = try JSONDecoder().decode(RouteTemplate.self, from: data)
    let available = Set(nodes.map(\.tag))
    let allowed = available.union(["block", "direct"])
    let group = [template.route] + template.backups
    guard allowed.contains(template.route), (5...3600).contains(template.interval),
      template.backups.isEmpty
        || (Set(group).count == group.count && Set(group).isSubset(of: available)),
      Set(template.bindings.keys).isSubset(of: Set(clients.map { $0.id.uuidString })),
      template.bindings.values.allSatisfy({ $0.isEmpty || allowed.contains($0) }),
      Set(template.rules.map(\.id)).count == template.rules.count
    else { throw bad }
    for rule in template.rules {
      guard allowed.contains(rule.action) else { throw bad }
      _ = try rule.json(clients: clients)
    }
    var copy = self
    copy.automatic = nil
    if let selector = template.automaticNode {
      guard template.route == "block", template.backups.isEmpty, !nodes.isEmpty else { throw bad }
      if selector == "*" {
        copy.automatic = "*"
      } else {
        guard let node = nodes.first(where: { $0.tag == selector }) else { throw bad }
        copy.automatic = node.host.lowercased()
      }
    }
    copy.route = template.route
    copy.backups = template.backups
    copy.interval = template.interval
    copy.rules = template.rules
    if let regional = template.regional {
      if let id = regional.client, !clients.contains(where: { $0.id == id }) { throw bad }
      _ = try regional.domains()
    }
    copy.regional = template.regional
    for index in clients.indices {
      if let tag = template.bindings[clients[index].id.uuidString] {
        copy.clients[index].route = tag
      }
    }
    return copy
  }

  func importRules(_ data: Data) throws -> [Rule] {
    let bad = RelayError(tr("Некорректный набор правил", "Invalid rule set"))
    guard data.count <= 1_048_576 else { throw bad }
    let imported = try JSONDecoder().decode([Rule].self, from: data)
    let allowed = Set(nodes.map(\.tag) + ["block", "direct"])
    return try imported.map { original in
      guard allowed.contains(original.action) else { throw bad }
      _ = try original.json(clients: clients)
      var copy = original
      copy.id = UUID()
      return copy
    }
  }

  // Mirror the AsIs strategy and ordering in config(). No DNS queries or guesses
  // about rules that require geo data or an unspecified sniffed protocol.
  func preview(_ address: String, port: Int? = nil, proto: String = "", client: UUID? = nil) throws
    -> RoutePrediction
  {
    let host = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard addressOK(host), port.map({ (1...65535).contains($0) }) ?? true else {
      throw RelayError(
        tr("Введите домен или IP и корректный порт", "Enter a domain or IP and a valid port"))
    }
    let ip = addressBytes(host)
    for (index, rule) in rules.enumerated() where rule.client == nil || rule.client == client {
      _ = try rule.json(clients: clients)
      let matches: Bool
      switch rule.field {
      case "domain":
        let domain = rule.value.lowercased()
        matches = ip == nil && (host == domain || host.hasSuffix("." + domain))
      case "ip": matches = ip.map { containsAddress(rule.value, $0) } ?? false
      case "geoip": if ip == nil { continue } else { return .unknown(index + 1) }
      case "geosite": if ip != nil { continue } else { return .unknown(index + 1) }
      case "protocol":
        if proto.isEmpty { return .unknown(index + 1) }
        matches = rule.value == proto
      case "port":
        guard let port else { return .unknown(index + 1) }
        matches = Int(rule.value) == port
      default: return .unknown(index + 1)
      }
      if matches { return .rule(index + 1, rule.action) }
    }
    if let regional, ip == nil, regional.client == nil || regional.client == client,
      let name = try regional.domains().first(where: { host == $0 || host.hasSuffix("." + $0) })
    {
      return .regional(name)
    }
    if let route = clients.first(where: { $0.id == client })?.route, !route.isEmpty {
      return .client(route)
    }
    return .fallback(route)
  }

  mutating func connect(_ tag: String, client: UUID?) {
    let remote = nodes.contains { $0.tag == tag }
    guard remote || ["direct", "block"].contains(tag) || (client != nil && tag.isEmpty) else {
      return
    }
    if let client {
      if let index = clients.firstIndex(where: { $0.id == client }) { clients[index].route = tag }
    } else {
      automatic = nil
      if !remote || nodes.contains(where: { $0.tag == tag && $0.isUDP }) {
        backups = []
      } else if let index = backups.firstIndex(of: tag) {
        backups[index] = route
      }
      route = tag
    }
  }
}
