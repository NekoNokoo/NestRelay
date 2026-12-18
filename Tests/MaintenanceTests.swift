import XCTest

@testable import RelayCore

final class MaintenanceTests: XCTestCase {
  private func simulate(_ action: VPSAction, fault: String = "") throws -> Int32 {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let token = UUID()
    let setup = #"""
      set -eu
      mkdir relay-awg relay-vps
      echo '\#(token.uuidString)' | tee relay-vps/token >relay-awg/token
      touch relay-vps/{key.pem,cert.pem,committed} relay-awg/start.sh
      echo secret >relay-vps/config.json
      echo 'ListenPort = 51820' >relay-awg/awg0.conf
      echo old >relay-vps/xray
      cat >relay-vps/service <<'SERVICE'
      # \#(token.uuidString)
      \#(VPSRequest().service)
      SERVICE
      cp relay-vps/service relay-vps.service
      root=$PWD
      fault='\#(fault)'
      case "$fault" in
        unit) echo other >>relay-vps.service;;
        extra) touch relay-awg/.foreign;;
        token) echo other >relay-vps/token;;
        link) ln -sf key.pem relay-vps/cert.pem;;
        same) echo new >relay-vps/xray;;
      esac
      flock(){ :; }
      sleep(){ :; }
      curl(){ touch xray.zip; }
      sha256sum(){ cat >/dev/null; [[ $fault != hash ]]; }
      unzip(){ echo new; }
      systemctl(){
        case "$1" in
          show) if [[ "$*" == *FragmentPath* ]]; then echo "$root/relay-vps.service"; fi;;
          is-enabled|is-active) return 0;;
          *) echo "$*" >>"$root/log";;
        esac
      }
      docker(){
        case "$1" in
          ps) printf '%064d\n' 1;;
          inspect)
            if [[ "$*" == *Labels* ]]; then
              if [[ $fault == owner ]]; then echo other; else cat "$root/relay-awg/token"; fi
            elif [[ "$*" == *Image* ]]; then echo "$image"
            else printf '%064d\n' 1; fi;;
          exec) [[ $fault != readiness ]] || return 1; if [[ "$*" == *listen-port* ]]; then echo 51820; fi;;
          create) [[ $fault != run ]] || return 1; printf '%064d\n' 2;;
          start) echo "docker $*" >>"$root/log"; [[ $fault != start || $2 == *1 ]];;
          rm) echo "docker $*" >>"$root/log"; [[ $fault != remove ]];;
          pull) :;;
          *) echo "docker $*" >>"$root/log";;
        esac
      }
      """#
    let script = (setup + "\n" + VPSMaintenance.script(action: action, token: token))
      .replacingOccurrences(of: "/opt/relay-", with: root.path + "/relay-")
      .replacingOccurrences(
        of: "/etc/systemd/system/relay-vps.service", with: root.path + "/relay-vps.service"
      )
      .replacingOccurrences(of: "$EUID == 0", with: "1 == 1")
    let p = Process()
    p.currentDirectoryURL = root
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = ["-c", script]
    p.environment = ["PATH": "/usr/bin:/bin"]
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    let log = (try? String(contentsOf: root.appendingPathComponent("log"))) ?? ""
    if action == .remove && fault.isEmpty {
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["log"])
      XCTAssertTrue(log.contains("disable"))
      XCTAssertTrue(log.contains("docker rm"))
    } else {
      XCTAssertEqual(
        try String(contentsOf: root.appendingPathComponent("relay-vps/config.json")), "secret\n")
      let changed = action == .reinstall || action == .update
      XCTAssertEqual(
        try String(contentsOf: root.appendingPathComponent("relay-vps/xray")),
        changed && (fault.isEmpty || fault == "same") ? "new\n" : "old\n")
      if fault == "remove" {
        XCTAssertTrue(log.contains("enable --now"))
        XCTAssertTrue(
          FileManager.default.fileExists(
            atPath: root.appendingPathComponent("relay-vps.service").path))
      } else if ["run", "start", "readiness"].contains(fault) {
        if fault != "run" { XCTAssertTrue(log.contains("docker rm -f")) }
        XCTAssertTrue(log.contains("docker start"))
      } else if !fault.isEmpty {
        XCTAssertTrue(log.isEmpty)
      } else {
        XCTAssertTrue(log.contains("restart"))
      }
    }
    return p.terminationStatus
  }

  func testManagement() throws {
    for action in VPSAction.allCases { XCTAssertEqual(try simulate(action), 0) }
    XCTAssertEqual(try simulate(.update, fault: "same"), 0)
  }

  func testRefusesForeignFilesBeforeMutation() throws {
    XCTAssertNotEqual(try simulate(.remove, fault: "remove"), 0)
    for fault in ["unit", "extra", "token", "link", "owner"] {
      XCTAssertNotEqual(try simulate(.remove, fault: fault), 0)
    }
  }

  func testRestoresOldReleaseAfterFailedInstall() throws {
    for fault in ["hash", "run", "start", "readiness"] {
      XCTAssertNotEqual(try simulate(.reinstall, fault: fault), 0)
    }
  }
}
