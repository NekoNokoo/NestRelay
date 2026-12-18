import CoreImage
import Foundation
import ImageIO

enum NodeImport {
  private static var invalid: RelayError {
    RelayError(
      tr(
        "Вставьте ссылку VLESS, Hysteria 2 или исходящую конфигурацию VLESS в JSON.",
        "Expected a VLESS or Hysteria 2 link, or a VLESS outbound in JSON."))
  }

  static func parse(_ input: String) throws -> [Node] {
    guard input.utf8.count <= 1_048_576 else { throw invalid }
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw invalid }
    if text.first != "{" && text.first != "[" {
      let links = text.split(whereSeparator: \.isNewline).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      .filter { !$0.isEmpty }
      guard !links.isEmpty, links.count <= 256 else { throw invalid }
      return try links.map(Node.parse)
    }
    guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw invalid }
    let list: [JSON]
    if let root = json as? JSON {
      if let outbounds = root["outbounds"] as? [JSON] {
        try check(root, ["outbounds"])
        list = outbounds
      } else {
        list = [root]
      }
    } else if let array = json as? [JSON] {
      list = array
    } else {
      throw invalid
    }
    guard !list.isEmpty, list.count <= 256 else { throw invalid }
    return try list.map(outbound)
  }

  // Never forward an imported dictionary to Xray. Only validated Node fields survive.
  private static func check(_ object: JSON, _ allowed: Set<String>) throws {
    if let unsupported = object.keys.first(where: { !allowed.contains($0) }) {
      let key = unsupported.prefix(48).filter {
        $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")
      }
      throw RelayError(
        tr("Неподдерживаемый параметр Xray", "Unsupported Xray parameter") + " · " + key)
    }
  }

  private static func string(_ object: JSON, _ key: String, default fallback: String = "") throws
    -> String
  {
    guard let value = object[key] else { return fallback }
    guard let text = value as? String, !text.contains("\0") else { throw invalid }
    return text
  }

  private static func outbound(_ raw: JSON) throws -> Node {
    try check(raw, ["tag", "protocol", "settings", "streamSettings"])
    guard raw["protocol"] as? String == "vless", let settings = raw["settings"] as? JSON,
      let stream = raw["streamSettings"] as? JSON
    else { throw invalid }
    let server: JSON
    let user: JSON
    if let next = settings["vnext"] as? [JSON] {
      try check(settings, ["vnext"])
      guard next.count == 1, let endpoint = next.first, let users = endpoint["users"] as? [JSON],
        users.count == 1, let account = users.first
      else { throw invalid }
      try check(endpoint, ["address", "port", "users"])
      try check(account, ["id", "flow", "encryption"])
      server = endpoint
      user = account
    } else {
      try check(settings, ["address", "port", "id", "flow", "encryption"])
      server = settings
      user = settings
    }
    guard let number = server["port"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      let port = Int(exactly: number), let id = UUID(uuidString: try string(user, "id")),
      try string(user, "encryption", default: "none") == "none"
    else { throw invalid }
    let host = try string(server, "address")
    var node = Node(name: try string(raw, "tag", default: host), host: host, port: port, user: id)
    node.flow = try string(user, "flow")
    node.security = try string(stream, "security")
    node.transport = try string(stream, "network", default: "tcp")
    if node.transport == "raw" { node.transport = "tcp" }
    guard ["reality", "tls"].contains(node.security) else { throw invalid }
    let key = node.security + "Settings"
    var allowed: Set<String> = ["security", "network", key]
    if node.transport == "xhttp" { allowed.insert("xhttpSettings") }
    try check(stream, allowed)
    guard let tls = (stream[key] ?? JSON()) as? JSON else { throw invalid }
    node.sni = try string(tls, "serverName", default: host)
    if node.security == "reality" {
      try check(tls, ["serverName", "fingerprint", "password", "publicKey", "shortId", "spiderX"])
      guard tls["password"] == nil || tls["publicKey"] == nil else { throw invalid }
      node.key = try string(tls, tls["password"] == nil ? "publicKey" : "password")
      node.sid = try string(tls, "shortId")
      node.spider = try string(tls, "spiderX")
      node.fp = try string(tls, "fingerprint", default: "chrome")
    } else {
      try check(tls, ["serverName", "fingerprint", "alpn"])
      node.fp = try string(tls, "fingerprint")
      if let value = tls["alpn"] {
        guard let alpn = value as? [String],
          alpn.allSatisfy({ !$0.isEmpty && !$0.contains(",") })
        else { throw invalid }
        node.alpn = alpn.joined(separator: ",")
      }
    }
    if let value = stream["xhttpSettings"] {
      guard let http = value as? JSON else { throw invalid }
      try check(http, ["path", "mode", "host"])
      node.path = try string(http, "path", default: "/")
      node.httpHost = try string(http, "host")
      node.mode = try string(http, "mode", default: "auto")
    }
    try node.validate()
    guard node.link().utf8.count < 16384 else { throw invalid }
    return node
  }

  static func qr(_ url: URL) throws -> [Node] {
    let error = RelayError(tr("Не удалось прочитать QR-код.", "Could not read QR code."))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 3072,
    ]
    guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let detector = CIDetector(
        ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    else { throw error }
    let codes = detector.features(in: CIImage(cgImage: image)).compactMap {
      ($0 as? CIQRCodeFeature)?.messageString
    }
    guard !codes.isEmpty else { throw error }
    return try codes.flatMap(parse)
  }
}
