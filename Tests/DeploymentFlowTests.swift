import Foundation
import XCTest

@testable import RelayCore

// Exercise the generated Bash transaction in a private directory. Linux service
// managers and Docker are fixtures. OpenSSL, Xray key generation, JSON and -test
// use the actual local executables. No network, root, SSH or real deployment.
final class DeploymentFlowTests: XCTestCase {
  private let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
  private let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".cache/xray")
  override func setUpWithError() throws {
    try FileManager.default.createDirectory(
      at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

  private func run(_ original: String, fail: Bool = false) throws -> (Int32, String) {
    let shims = #"""
      export PATH=/usr/bin:/bin
      root="\#(home.path)"
      systemd-run(){ :; }
      systemctl(){
        case "$1" in
          --version) echo "systemd 255";;
          start) "$root/vps/xray" run -test -c "$root/vps/config.json" >&2;;
          is-active) [[ -f "$root/relay-vps.service" ]];;
        esac
      }
      uname(){ echo x86_64; }
      ss(){ :; }
      df(){ printf 'header\ndisk X X 4096\n'; }
      flock(){ :; }
      sha256sum(){
        if [[ "${1:-}" == "-c" ]]; then cat >/dev/null; else /usr/bin/shasum -a 256; fi
      }
      curl(){ : >xray.zip; }
      unzip(){ cat '\#(engine.path)'; }
      docker(){
        case "$1" in
          run)
            if [[ "$2" == --rm ]]; then
              for i in 1 2 3 4; do openssl rand -base64 32; done
              touch "$root/awg/awg0.conf"
            else
              \#(fail ? "return 1" : "echo test")
            fi;;
          exec) if [[ "$3" == awg ]]; then echo 51820; fi;;
        esac
      }
      """#
    var script =
      original
      .replacingOccurrences(of: "export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C", with: shims)
      .replacingOccurrences(of: "/opt/relay-vps", with: home.path + "/vps")
      .replacingOccurrences(of: "/opt/relay-awg", with: home.path + "/awg")
      .replacingOccurrences(
        of: "/etc/systemd/system/relay-vps.service", with: home.path + "/relay-vps.service"
      )
      .replacingOccurrences(
        of: #"\/run\/credentials\/relay-vps.service\/"#, with: home.path + "/vps/"
      )
      .replacingOccurrences(of: "/run/credentials/relay-vps.service/", with: home.path + "/vps/")
      .replacingOccurrences(
        of: "$EUID == 0 && -f /etc/os-release && -d /run/systemd/system", with: "1 == 1"
      )
      .replacingOccurrences(of: ". /etc/os-release", with: "ID=debian")
      .replacingOccurrences(of: "-c /dev/net/tun", with: "1 == 1")
      .replacingOccurrences(of: "-S /var/run/docker.sock", with: "1 == 1")
    // Avoid invoking real machine service managers even on a developer machine.
    guard script.contains("systemctl(){"), !script.contains("/opt/relay-"),
      !script.contains("apt-get "), !script.contains("/etc/systemd/")
    else { throw RelayError("unsafe test fixture") }
    script = "(\n" + script + "\n) </dev/null\n"
    let p = Process()
    let input = Pipe()
    let output = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.environment = ["PATH": "/usr/bin:/bin"]
    p.currentDirectoryURL = home
    p.arguments = ["-s"]
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    try p.run()
    try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
    try input.fileHandleForWriting.close()
    let response = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: response, as: UTF8.self))
  }

  func testSwitchAllExitsWithoutChangingClient() throws {
    let request = VPSRequest()
    let info = try request.inspection("RELAY_CHECK debian x86_64 4096 1")
    let (code, output) = try run(request.install(info: info, sshPort: 22))
    XCTAssertEqual(code, 0)
    let store = ServiceStore(root: home.appendingPathComponent("service"))
    try store.prepare()
    let service = Supervisor(store: store, engine: engine)
    defer { service.shutdown() }
    var gateway = try Gateway.create(engine: engine)
    gateway.listen = "127.0.0.1"
    gateway.sni = "localhost"
    gateway.port = Int.random(in: 40000...49000)
    let client = Client(name: "test")
    gateway.clients = [client]
    gateway.nodes = try request.profiles(output: output, host: "127.0.0.1", info: info)
    let profile = try gateway.link(client)
    for node in gateway.nodes + [gateway.nodes[0]] {
      gateway.connect(node.tag, client: nil)
      XCTAssertTrue(service.replace(with: gateway, persist: true))
      XCTAssertTrue(store.state?.running == true)
      XCTAssertEqual(store.state?.route, node.tag)
      XCTAssertEqual(service.bridges.count, node.amnezia == nil ? 0 : 1)
      XCTAssertEqual(try gateway.link(client), profile)
    }
  }

  func testCombinedConfigurationAndCommit() throws {
    let request = VPSRequest()
    let info = try request.inspection("RELAY_CHECK debian x86_64 4096 1")
    let (code, output) = try run(request.install(info: info, sshPort: 22))
    XCTAssertEqual(code, 0)
    guard code == 0 else { return }
    let nodes = try request.profiles(output: output, host: "vps.example", info: info)
    let config =
      try JSONSerialization.jsonObject(
        with: Data(contentsOf: home.appendingPathComponent("vps/config.json"))) as! JSON
    let entries = try XCTUnwrap(config["inbounds"] as? [JSON])
    XCTAssertEqual(Set(entries.compactMap { $0["protocol"] as? String }), ["vless", "hysteria"])
    XCTAssertEqual(nodes.count, 3)
    XCTAssertEqual(try run(request.commit()).0, 0)
    XCTAssertEqual(try run(request.rollback()).0, 71)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: home.appendingPathComponent("vps/committed").path))
  }

  func testAWGFailureUndoesBothParts() throws {
    let request = VPSRequest()
    let info = try request.inspection("RELAY_CHECK debian x86_64 4096 1")
    let code = try run(request.install(info: info, sshPort: 22), fail: true).0
    XCTAssertEqual(code, 88)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [])
  }
}
