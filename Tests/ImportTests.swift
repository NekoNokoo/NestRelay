import CoreImage
import XCTest

@testable import RelayCore

final class ImportTests: XCTestCase {
  private let link =
    "vless://532b50dc-561a-49b3-9b3d-c7dfbe6848d2@relay.example:443?security=tls#West"
  private let outbound = """
    {"protocol":"vless","tag":"West","settings":{"vnext":[{"address":"relay.example","port":443,
    "users":[{"id":"532b50dc-561a-49b3-9b3d-c7dfbe6848d2","encryption":"none"}]}]},
    "streamSettings":{"security":"tls","network":"raw","tlsSettings":{"serverName":"relay.example"}}}
    """

  func testLinksAndOutboundListsAreAtomic() throws {
    let second = link.replacingOccurrences(of: "West", with: "East")
    XCTAssertEqual(try NodeImport.parse("  \(link)\r\n\n\(second)").map(\.name), ["West", "East"])
    XCTAssertThrowsError(try NodeImport.parse(link + "\ninvalid"))
    XCTAssertThrowsError(try NodeImport.parse(" \n"))
    XCTAssertThrowsError(try NodeImport.parse("[]"))
    let expected = try Node.parse(link).link()
    for json in [outbound, "[\(outbound)]", #"{"outbounds":[\#(outbound)]}"#] {
      XCTAssertEqual(try NodeImport.parse(json).map { $0.link() }, [expected])
    }
    let pair = try NodeImport.parse(#"{"outbounds":[\#(outbound),\#(outbound)]}"#)
    XCTAssertEqual(pair.count, 2)
    XCTAssertNotEqual(pair.first?.tag, pair.last?.tag)
  }

  func testGeneratedXHTTPRealitySurvivesImport() throws {
    var node = Node(
      host: "example.org", transport: "xhttp", sni: "sni.example",
      key: Data(repeating: 1, count: 32).b64url, sid: "02af",
      path: "/route", httpHost: "cdn.example", mode: "packet-up", spider: "/index")
    node.name = node.tag
    let data = try JSONSerialization.data(withJSONObject: node.outbound())
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertEqual(try NodeImport.parse(text).first?.link(), node.link())
    XCTAssertEqual(
      try NodeImport.parse(text.replacingOccurrences(of: "password", with: "publicKey")).first?
        .link(), node.link())
  }

  func testCompactSettingsWithTLSAndALPN() throws {
    let json = """
      {"protocol":"vless","settings":{"address":"relay.example","port":443,
       "id":"532b50dc-561a-49b3-9b3d-c7dfbe6848d2","encryption":"none"},
       "streamSettings":{"security":"tls","tlsSettings":{"alpn":["h2","http/1.1"]}}}
      """
    let node = try XCTUnwrap(NodeImport.parse(json).first)
    XCTAssertEqual(node.alpn, "h2,http/1.1")
    XCTAssertEqual(node.sni, "relay.example")
    XCTAssertThrowsError(try NodeImport.parse(json.replacingOccurrences(of: "h2", with: "h2,h3")))
  }

  func testUnknownAndInvalidFieldsAreRejectedAtEveryLevel() {
    for (key, value) in [
      ("protocol", #""sendThrough":"127.0.0.1""#),
      ("security", #""sockopt":{"dialerProxy":"direct"}"#),
      ("serverName", #""allowInsecure":true"#),
      ("id", #""level":2"#), ("vnext", #""extra":true"#),
    ] {
      let json = outbound.replacingOccurrences(of: "\"\(key)\":", with: "\(value),\"\(key)\":")
      XCTAssertThrowsError(try NodeImport.parse(json))
    }
    for invalid in ["true", "null", "0", "1.1", "65536", "\"443\""] {
      XCTAssertThrowsError(
        try NodeImport.parse(outbound.replacingOccurrences(of: "443", with: invalid)))
    }
    XCTAssertThrowsError(try NodeImport.parse(#"{"routing":{},"outbounds":[\#(outbound)]}"#))
    XCTAssertThrowsError(
      try NodeImport.parse(outbound.replacingOccurrences(of: "none", with: "aes")))
  }

  func testReadQRCodeFromLocalPNG() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    let qr = try XCTUnwrap(
      CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(link.utf8)])?
        .outputImage)
    let image = qr.composited(
      over: CIImage(color: .white).cropped(to: qr.extent.insetBy(dx: -5, dy: -5)))
    try CIContext().writePNGRepresentation(
      of: image.transformed(by: .init(scaleX: 6, y: 6)),
      to: url, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    XCTAssertEqual(try NodeImport.qr(url).map(\.name), ["West"])
    XCTAssertThrowsError(try NodeImport.qr(URL(string: "https://example.invalid/code.png")!))
  }
}
