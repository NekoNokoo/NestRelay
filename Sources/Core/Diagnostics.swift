import Darwin
import Foundation
import Network

enum Diagnostics {
  enum PortStatus { case available, inUse, invalid, failed }

  static func portStatus(host: String, port: Int) -> PortStatus {
    guard (1...65535).contains(port), !host.contains("\0") else { return .invalid }
    var hints = addrinfo()
    hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
    hints.ai_socktype = SOCK_STREAM
    var addresses: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &addresses) == 0, let addresses else {
      return .invalid
    }
    defer { freeaddrinfo(addresses) }
    let address = addresses.pointee
    let fd = socket(address.ai_family, SOCK_STREAM, 0)
    guard fd >= 0 else { return .failed }
    defer { close(fd) }
    if bind(fd, address.ai_addr, address.ai_addrlen) == 0 { return .available }
    return errno == EADDRINUSE ? .inUse : .failed
  }

  private static func interfaces() -> [String: [String]] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return [:] }
    defer { freeifaddrs(head) }
    var result = [String: [String]]()
    var cursor: UnsafeMutablePointer<ifaddrs>? = head
    while let entry = cursor?.pointee {
      cursor = entry.ifa_next
      guard entry.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP),
        let addr = entry.ifa_addr, [AF_INET, AF_INET6].contains(Int32(addr.pointee.sa_family))
      else { continue }
      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard
        getnameinfo(
          addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count),
          nil, 0, NI_NUMERICHOST) == 0
      else { continue }
      result[String(cString: entry.ifa_name), default: []].append(String(cString: buffer))
    }
    return result
  }

  static func isSharedIPv4(_ value: String) -> Bool {
    guard let address = IPv4Address(value) else { return false }
    return address.rawValue[0] == 100 && (64...127).contains(address.rawValue[1])
  }

  static func parseAddress(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.contains("\0"), !value.contains("%"),
      IPv4Address(value) != nil || IPv6Address(value) != nil
    else { return nil }
    return value
  }

  private static func publicIP() async -> String? {
    guard let url = URL(string: "https://api64.ipify.org") else { return nil }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = 6
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    guard let (data, response) = try? await session.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 64
    else { return nil }
    return parseAddress(String(decoding: data, as: UTF8.self))
  }

  private enum Probe { case ready(Int), dnsFailure, failed }

  // One TCP handshake, including name resolution. No credentials or protocol data are sent.
  private static func probe(_ host: String, _ port: Int) async -> Probe {
    guard !host.contains("\0"), addressOK(host), (1...65535).contains(port),
      let endpoint = NWEndpoint.Port(rawValue: UInt16(port)), !Task.isCancelled
    else { return .failed }
    let connection = NWConnection(host: .init(host), port: endpoint, using: .tcp)
    defer { connection.cancel() }
    let start = DispatchTime.now().uptimeNanoseconds
    let states = AsyncStream<Probe> { stream in
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
          stream.yield(.ready(Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)))
        case .failed(.dns), .waiting(.dns): stream.yield(.dnsFailure)
        case .failed, .waiting, .cancelled: stream.yield(.failed)
        default: return
        }
        stream.finish()
      }
      connection.start(queue: .global(qos: .utility))
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) { stream.finish() }
    }
    for await result in states { return result }
    return .failed
  }

  static func latency(host: String, port: Int) async -> Int? {
    if case .ready(let ms) = await probe(host, port) { return ms }
    return nil
  }

  static func ingress(host: String, port: Int) async -> String {
    let name = host.lowercased()
    guard !name.contains("\0"), addressOK(name), name != "localhost", !name.hasSuffix(".localhost"),
      name != "0.0.0.0", name != "::", IPv4Address(name)?.isLoopback != true,
      IPv6Address(name)?.isLoopback != true, (1...65535).contains(port)
    else {
      return tr(
        "Вход · укажите внешний IP или домен и порт для клиентов.",
        "Ingress · specify a public IP or domain and port for clients.")
    }
    switch await probe(name, port) {
    case .ready(let ms):
      let dns = parseAddress(name) == nil ? "DNS ✓ · " : ""
      return dns + tr(
        "Вход TCP \(port) с Mac · \(ms) мс. Возможен NAT loopback. Подтвердите доступ из другой сети.",
        "Ingress TCP \(port) from Mac · \(ms) ms. NAT loopback possible. Verify from another network.")
    case .dnsFailure:
      return tr(
        "Вход · DNS не вернул адрес. Проверьте записи A и AAAA домена.",
        "Ingress · DNS lookup failed. Check the domain’s A and AAAA records.")
    case .failed:
      return tr(
        "Вход TCP \(port) с Mac недоступен. Роутер может не поддерживать NAT loopback. Проверьте проброс из другой сети.",
        "Ingress TCP \(port) unreachable from Mac. Router may lack NAT loopback. Verify forwarding from another network.")
    }
  }

  static func report(
    host: String, port: Int, remoteHost: String?, remotePort: Int?, external: Bool,
    ingressHost: String? = nil
  )
    async -> [String]
  {
    let addresses = interfaces()
    let all = addresses.values.flatMap { $0 }
    var lines = addresses.sorted { $0.key < $1.key }.map { name, ips in
      name + " · " + ips.joined(separator: ", ")
    }
    for version in [4, 6] {
      let present = all.contains { $0.contains(":") == (version == 6) }
      lines.append(
        "IPv\(version) · "
          + (present
            ? tr("Есть локальный адрес", "Local address found")
            : tr("Нет локального адреса", "No local address")))
    }
    lines.append(
      all.contains(where: isSharedIPv4)
        ? tr(
          "Адрес 100.64.0.0/10 может принадлежать VPN или сети провайдера. При CGNAT проброса на роутере недостаточно. Запросите публичный IP у провайдера.",
          "100.64.0.0/10 may indicate VPN or ISP addressing. Under CGNAT, forwarding alone is insufficient. Ask your ISP for a public IP.")
        : tr(
          "CGNAT не исключён. Сверьте WAN IPv4 роутера с данными провайдера. VPN может скрывать адрес провайдера.",
          "CGNAT is inconclusive. Confirm router WAN IPv4 with your ISP. A VPN may mask the ISP address."))
    let local: String
    switch portStatus(host: host, port: port) {
    case .available: local = tr("Свободен на Mac", "Available on this Mac")
    case .inUse:
      local = tr(
        "Занят. Если Nest Relay уже слушает этот порт, это нормально. Иначе выберите свободный порт и обновите проброс.",
        "Busy. Expected if Nest Relay is listening. Otherwise choose a free port and update forwarding.")
    case .invalid: local = tr("Проверьте IP и порт", "Check IP and port")
    case .failed:
      local = tr("Проверьте локальный IP и права доступа", "Check local IP and permissions")
    }
    lines.append("TCP \(port) · " + local)
    if let ip = parseAddress(host),
      IPv4Address(ip)?.isLoopback == true || IPv6Address(ip)?.isLoopback == true
    {
      lines.append(
        tr(
          "\(ip) доступен только на Mac. Для других устройств выберите адрес локальной сети.",
          "\(ip) is Mac-only. Choose a LAN address to accept other devices."))
    } else {
      lines.append(
        tr(
          "Вход из интернета не проверен. Проверьте проброс порта, брандмауэр и подключение из другой сети.",
          "Internet ingress untested. Check port forwarding and firewall, then test from a different network."
        ))
    }
    if let remoteHost, let remotePort {
      switch await probe(remoteHost, remotePort) {
      case .ready(let ms):
        lines.append(tr("Удалённый TCP · \(ms) мс", "Remote TCP · \(ms) ms"))
        lines.append(
          parseAddress(remoteHost) == nil
            ? tr("DNS · адрес получен", "DNS · name resolved")
            : tr("DNS · указан IP", "DNS · IP literal"))
      case .dnsFailure:
        lines.append(tr("DNS · проверьте имя сервера и DNS", "DNS · check hostname and resolver"))
      case .failed:
        lines.append(
          tr(
            "Удалённый TCP недоступен. Проверьте сеть, адрес и порт.",
            "Remote TCP unavailable. Check network, address and port."))
      }
    } else {
      lines.append(
        tr(
          "Для проверки DNS и задержки выберите сервер.", "Select a server to test DNS and latency."
        ))
    }
    if external {
      async let lookup = publicIP()
      if let ingressHost {
        lines.append(await ingress(host: ingressHost, port: port))
      }
      let ip = await lookup ?? tr("Нет ответа", "No response")
      lines.append(tr("IP выхода Mac с учётом VPN", "Mac exit IP including VPN") + " · \(ip) (ipify)")
    } else {
      lines.append(tr("Запрос публичного IP отключён.", "Public IP lookup disabled."))
    }
    lines.append(
      tr(
        "IP выхода клиента, утечки DNS и потери пакетов проверяйте на подключённом клиенте.",
        "Check exit IP, DNS leaks and packet loss on the connected client."))
    return lines
  }
}
