import Foundation

struct VPSInfo {
  let os: String
  let arch: String
  let freeMB: Int
  let hasDocker: Bool
}

struct VPSRequest {
  var sni = "www.apple.com"
  var port = 443
  var hyPort = 443
  var awgPort = 51820
  var installDocker = false
  fileprivate let token = UUID()
  private let user = UUID()
  private let hyPassword = UUID().uuidString
  private let sid = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
  private var timer: String { "relay-expire-" + token.uuidString }
  private var invalid: RelayError {
    RelayError(tr("Проверьте порты и домен REALITY", "Check ports and REALITY domain"))
  }
  private var malformed: RelayError {
    RelayError(tr("Неожиданный ответ VPS", "Unexpected VPS response"))
  }

  private func validate(sshPort: Int) throws {
    guard [port, hyPort, awgPort, sshPort].allSatisfy({ (1...65535).contains($0) }),
      port != sshPort, hyPort != awgPort, addressOK(sni), sni.contains("."),
      sni.last?.isLetter == true, !sni.contains(":"), !sni.contains("\0")
    else { throw invalid }
  }

  // These fragments run inside a root Bash, with no local shell and no arbitrary host input.
  private var env: String {
    #"""
    set +x
    set -euo pipefail
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
    umask 077
    dir=/opt/relay-vps
    unit=/etc/systemd/system/relay-vps.service
    token='\#(token.uuidString)'
    timer='\#(timer)'
    """#
  }

  func preflight(sshPort: Int) throws -> String {
    try validate(sshPort: sshPort)
    return #"""
      \#(env)
      [[ $EUID == 0 && -f /etc/os-release && -d /run/systemd/system ]] || exit 60
      . /etc/os-release
      [[ "$ID" == ubuntu || "$ID" == debian ]] || exit 60
      for cmd in ss curl openssl sha256sum systemctl systemd-run flock base64 awk df; do
        command -v "$cmd" >/dev/null || exit 61
      done
      command -v unzip >/dev/null || command -v python3 >/dev/null || exit 61
      version=$(systemctl --version | awk 'NR==1 {print $2}')
      [[ "$version" =~ ^[0-9]+$ && "$version" -ge 249 ]] || exit 60
      for path in "$dir" "$unit" /usr/local/etc/xray /etc/xray /etc/x-ui /usr/local/x-ui /etc/hysteria /etc/wireguard; do
        [[ ! -e "$path" && ! -L "$path" ]] || exit 62
      done
      ! command -v xray >/dev/null || exit 62
      ! command -v hysteria >/dev/null || exit 62
      units=$(systemctl list-unit-files --no-pager --no-legend --type=service) || exit 60
      if grep -Eiq '^(relay-vps|xray|v2ray|hysteria|x-ui|sing-box|outline|amnezia|openvpn|wg-quick@[^.]+)[.@-]' <<<"$units"; then exit 62; fi
      tcp=$(ss -H -ltn 'sport = :\#(port)') || exit 61
      udp=$(ss -H -uan 'sport = :\#(hyPort)') || exit 61
      [[ -z "$tcp" && -z "$udp" ]] || exit 63
      free=$(df -Pm / | awk 'NR==2 {print $4}')
      [[ "$free" =~ ^[0-9]+$ && "$free" -ge 1024 ]] || exit 64
      \#(try Amnezia.preflight(port:awgPort,installDocker:installDocker))
      docker=0
      if command -v docker >/dev/null; then
        docker=1
        active=$(docker -H unix:///var/run/docker.sock ps -a --format '{{.Names}} {{.Image}}') || exit 84
        if grep -Eiq '(xray|v2ray|hysteria|x-ui|sing-box|openvpn|outline|marzban|remnawave)' <<<"$active"; then exit 62; fi
      fi
      printf 'RELAY_CHECK %s %s %s %s\n' "$ID" "$(uname -m)" "$free" "$docker"
      """#
  }

  func inspection(_ result: String) throws -> VPSInfo {
    let parts = result.split(whereSeparator: \.isWhitespace).map(String.init)
    guard parts.count == 5, parts[0] == "RELAY_CHECK", ["ubuntu", "debian"].contains(parts[1]),
      parts[2] == "x86_64", let mb = Int(parts[3]), mb >= 1024, ["0", "1"].contains(parts[4])
    else { throw malformed }
    return VPSInfo(os: parts[1], arch: parts[2], freeMB: mb, hasDocker: parts[4] == "1")
  }

  private func server() throws -> String {
    let credentials = "/run/credentials/relay-vps.service/"
    let data = try Hysteria.server(
      port: hyPort, password: hyPassword, cert: credentials + "cert.pem",
      key: credentials + "key.pem")
    guard var config = try JSONSerialization.jsonObject(with: data) as? JSON,
      var entries = config["inbounds"] as? [JSON]
    else { throw malformed }
    let reality: JSON = [
      "target": sni + ":443", "serverNames": [sni], "privateKey": "RELAY_PRIVATE_KEY",
      "shortIds": [sid],
    ]
    let vless: JSON = [
      "port": port, "protocol": "vless",
      "settings": [
        "clients": [["id": user.uuidString, "flow": "xtls-rprx-vision"]], "decryption": "none",
      ] as JSON,
      "streamSettings": ["network": "tcp", "security": "reality", "realitySettings": reality]
        as JSON,
    ]
    entries.append(vless)
    config["inbounds"] = entries
    return String(
      decoding: try JSONSerialization.data(withJSONObject: config, options: .sortedKeys),
      as: UTF8.self)
  }

  static let xrayDownload = #"""
    curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 1 --max-time 100 \
      'https://github.com/XTLS/Xray-core/releases/download/v26.11.9/Xray-linux-64.zip' -o xray.zip || exit 67
    echo 'b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82  xray.zip' | sha256sum -c - >/dev/null || exit 67
    if command -v unzip >/dev/null; then unzip -p xray.zip xray >xray
    else python3 -I -c 'import zipfile,sys; sys.stdout.buffer.write(zipfile.ZipFile("xray.zip").read("xray"))' >xray
    fi
    rm -f xray.zip
    chmod 755 xray
    """#

  var service: String {
    #"""
    [Unit]
    Description=Relay VLESS + Hysteria 2
    After=network-online.target

    [Service]
    DynamicUser=yes
    LoadCredential=config.json:/opt/relay-vps/config.json
    LoadCredential=key.pem:/opt/relay-vps/key.pem
    LoadCredential=cert.pem:/opt/relay-vps/cert.pem
    ExecStartPre=/opt/relay-vps/xray run -test -c %d/config.json
    ExecStart=/opt/relay-vps/xray run -c %d/config.json
    Restart=on-failure
    RestartSec=3
    NoNewPrivileges=yes
    AmbientCapabilities=CAP_NET_BIND_SERVICE
    CapabilityBoundingSet=CAP_NET_BIND_SERVICE
    PrivateTmp=yes
    ProtectSystem=strict
    ProtectHome=yes
    StandardOutput=null
    StandardError=null

    [Install]
    WantedBy=multi-user.target
    """#
  }

  private var guardOwner: String {
    #"""
    [[ -d "$dir" && ! -L "$dir" && -f "$dir/token" && ! -L "$dir/token" && $(cat "$dir/token") == "$token" ]] || exit 70
    exec 9<"$dir/token"
    flock -w 30 9 || exit 70
    [[ ! -f "$dir/committed" ]] || exit 71
    """#
  }

  func rollback() throws -> String {
    #"""
    \#(env)
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then exit 0; fi
    \#(guardOwner)
    if [[ -e "$unit" || -L "$unit" ]]; then
      [[ ! -L "$unit" && "$(head -n 1 "$unit")" == "# $token" ]] || exit 70
      systemctl disable --now relay-vps.service >/dev/null 2>&1 || exit 72
      rm -f -- "$unit"
      systemctl daemon-reload
    fi
    \#(try Amnezia.rollback(token:token.uuidString))
    systemctl stop "$timer.timer" >/dev/null 2>&1 || true
    rm -f -- "$dir"/{cert.pem,key.pem,config.json,xray,xray.zip,rollback.sh,service,token}
    rmdir "$dir"
    """#
  }

  func commit() -> String {
    #"""
    \#(env)
    \#(guardOwner)
    systemctl is-active --quiet relay-vps.service || exit 69
    docker -H unix:///var/run/docker.sock exec relay-awg test -f /run/ready || exit 88
    systemctl enable relay-vps.service >/dev/null 2>&1 || exit 69
    touch "$dir/committed"
    systemctl stop "$timer.timer" >/dev/null 2>&1 || true
    rm -f -- "$dir/rollback.sh"
    echo RELAY_COMMITTED
    """#
  }

  func install(info: VPSInfo, sshPort: Int) throws -> String {
    guard info.arch == "x86_64", ["ubuntu", "debian"].contains(info.os),
      info.hasDocker || installDocker
    else { throw malformed }
    let check = try preflight(sshPort: sshPort)
    let awg = try Amnezia.install(
      port: awgPort, token: token.uuidString, installDocker: installDocker)
    // The transaction runs as one shell block. Nothing runs if SSH truncates the script.
    return #"""
      (
      \#(check)
      [[ "$ID" == "\#(info.os)" && "$docker" == "\#(info.hasDocker ? "1":"0")" ]] || exit 65
      mkdir -m 755 "$dir" || exit 62
      printf '%s\n' "$token" >"$dir/token"
      cat >"$dir/rollback.sh" <<'RELAY_UNDO'
      \#(try rollback())
      RELAY_UNDO
      trap 'rc=$?; trap - EXIT; /bin/bash "$dir/rollback.sh" >&2 || exit 72; exit "$rc"' EXIT
      trap 'exit 74' HUP TERM INT
      systemd-run --quiet --unit="$timer" --on-active=15m /bin/bash "$dir/rollback.sh" >&2 || exit 66
      cd "$dir"
      \#(Self.xrayDownload)
      keys=$(./xray x25519)
      priv=$(awk '/^PrivateKey:/{print $NF}' <<<"$keys")
      pub=$(awk '/^Password/{print $NF}' <<<"$keys")
      [[ "$priv" =~ ^[a-zA-Z0-9_-]{43}$ && "$pub" =~ ^[a-zA-Z0-9_-]{43}$ ]] || exit 68
      openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj '/CN=relay.invalid' \
        -addext 'subjectAltName=DNS:relay.invalid' -keyout key.pem -out cert.pem 2>/dev/null || exit 68
      pin=$(openssl x509 -in cert.pem -outform DER | sha256sum | awk '{print $1}')
      template='\#(try server())'
      printf '%s\n' "${template/RELAY_PRIVATE_KEY/$priv}" >config.json
      unset priv keys template
      cat >service <<'RELAY_UNIT'
      # \#(token.uuidString)
      \#(service)
      RELAY_UNIT
      chmod 644 service
      (set -C; cat service >"$unit") || exit 62
      chmod 644 "$unit"
      systemctl daemon-reload
      systemctl start relay-vps.service || exit 69
      sleep 1
      systemctl is-active --quiet relay-vps.service || exit 69
      printf 'RELAY_READY %s %s\n' "$pub" "$pin"
      \#(awg)
      trap - EXIT HUP TERM INT
      ) </dev/null
      """#
  }
}

extension VPSRequest {
  func node(output: String, host: String) throws -> Node {
    let fields = output.split(separator: " ", omittingEmptySubsequences: false)
    guard fields.count == 2, fields[0] == "RELAY_READY" else { throw malformed }
    let result = Node(
      name: "VLESS · " + host, host: host, port: port, user: user, sni: sni, key: String(fields[1]),
      sid: sid, flow: "xtls-rprx-vision", deployment: token)
    try result.validate()
    return result
  }

  func profiles(output: String, host: String, info: VPSInfo) throws -> [Node] {
    let lines = output.split(separator: "\n").map(String.init)
    guard lines.count == 8, try inspection(lines[0]).os == info.os else { throw malformed }
    let parts = lines[1].split(separator: " ").map(String.init)
    guard parts.count == 3 else { throw malformed }
    let first = try node(output: parts.prefix(2).joined(separator: " "), host: host)
    let hy = Node(
      name: "Hysteria 2 · " + host, host: host, port: hyPort, security: "tls",
      transport: "hysteria",
      sni: "relay.invalid", fp: "", hysteria: Hysteria(password: hyPassword, pin: parts[2]),
      deployment: token)
    try hy.validate()
    let profile = try Amnezia.profile(
      output: lines.dropFirst(2).joined(separator: "\n"), host: host, port: awgPort)
    let awg = Node(
      name: "AmneziaWG 3.1 · " + host, host: host, port: awgPort, security: "awg", transport: "awg",
      fp: "", amnezia: profile, deployment: token)
    try awg.validate()
    return [first, hy, awg]
  }

  func run(_ script: String, login: SSHLogin, key: SSHServerKey, timeout: TimeInterval = 35)
    throws -> String
  {
    // The wrapper converts exit status into a bounded diagnostic, never SSH stdout.
    let wrapped = """
      (
      \(script)
      ) </dev/null
      status=$?
      if [ "$status" -ne 0 ]; then printf '\\nRELAY_ERROR %d\\n' "$status"; fi
      exit 0
      """
    let output = try SSH.execute(login, key: key, script: wrapped, timeout: timeout)
    if let line = output.split(separator: "\n").last, line.hasPrefix("RELAY_ERROR ") {
      let code = Int(line.dropFirst(12)) ?? 1
      let reason: String
      switch code {
      case 60, 80:
        reason = tr(
          "Требуются Debian или Ubuntu x86_64 и systemd ≥ 249.",
          "Requires Debian or Ubuntu x86_64 and systemd ≥ 249.")
      case 61:
        reason = tr(
          "Нужны curl, openssl, ss, flock и unzip или python3.",
          "Install curl, openssl, ss, flock and unzip or python3.")
      case 62, 82:
        reason = tr(
          "Обнаружены VPN или файлы службы. Используйте чистый VPS.",
          "VPN or service files detected. Use a clean VPS.")
      case 63, 85:
        reason = tr(
          "Порт занят. Выберите свободные порты.", "A port is in use. Choose available ports.")
      case 64: reason = tr("Нужен 1 ГБ свободного места.", "1 GB of free space required.")
      case 65:
        reason = tr(
          "Состояние сервера изменилось. Повторите проверку.",
          "Server state changed. Repeat inspection.")
      case 66: reason = tr("Не удалось создать таймер отката.", "Could not schedule rollback.")
      case 67:
        reason = tr(
          "VPS не загрузил Xray или SHA-256 не совпал.", "Xray download or integrity check failed.")
      case 68, 69:
        reason = tr(
          "Не удалось подготовить или запустить Xray.", "Xray preparation or startup failed.")
      case 81:
        reason = tr("На VPS отсутствует /dev/net/tun.", "/dev/net/tun is unavailable on this VPS.")
      case 83:
        reason = tr(
          "Docker отсутствует. Разрешите его установку на первом шаге.",
          "Docker missing. Allow installation in step one.")
      case 84, 86:
        reason = tr(
          "Проверьте Docker и доступность пакета docker.io.",
          "Check Docker and availability of docker.io.")
      case 87, 88:
        reason = tr(
          "Не удалось загрузить или запустить контейнер AmneziaWG.",
          "AmneziaWG container pull or start failed.")
      case 70...72, 89:
        reason = tr(
          "Проверьте состояние Nest Relay на VPS перед повтором.",
          "Check Nest Relay state on your VPS before retrying.")
      default: throw SSH.failure(code: Int32(clamping: code), stderr: "")
      }
      throw RelayError(reason + " (\(code))")
    }
    return output
  }

  func inspect(login: SSHLogin, key: SSHServerKey) throws -> VPSInfo {
    try inspection(run(preflight(sshPort: login.port), login: login, key: key))
  }

  func deploy(login: SSHLogin, key: SSHServerKey, info: VPSInfo, previous: Set<UUID> = []) throws
    -> [Node]
  {
    let script = try install(info: info, sshPort: login.port)
    try Control.store.prepare()
    let file = Self.recovery
    _ = try Self.pending(file, previous: previous)
    var nodes: [Node]
    do {
      let output = try run(script, login: login, key: key, timeout: 600)
      nodes = try profiles(output: output, host: login.host, info: info)
      for i in nodes.indices {
        nodes[i].verifiedAtInstall = (try? ExitCheck.probe(nodes[i], engine: Control.engine)) != nil
      }
      guard nodes.contains(where: { $0.verifiedAtInstall == true }) else {
        throw RelayError(
          tr(
            "Ни один выход не ответил через ipify. Проверьте внешний доступ к портам и SNI.",
            "No route reached ipify. Check ingress ports and SNI."))
      }
      try Control.store.withLock { try Self.append(nodes, to: file, previous: previous) }
    } catch {
      do { _ = try run(rollback(), login: login, key: key) } catch {
        throw RelayError(
          tr(
            "Не удалось подтвердить откат. Проверьте VPS и таймер Nest Relay.",
            "Rollback could not be confirmed. Check the VPS and rollback timer."))
      }
      throw error
    }
    // Loss of the last SSH reply is ambiguous. Never delete profiles or tear
    // down an installation that might already have committed.
    guard
      (try? run(commit(), login: login, key: key).trimmingCharacters(in: .whitespacesAndNewlines))
        == "RELAY_COMMITTED"
    else {
      throw RelayError(
        tr(
          "Подтверждение потеряно. Восстановите профили в «Узлах» и проверьте VPS через 15 минут.",
          "Confirmation lost. Recover profiles from Nodes and recheck the VPS in 15 minutes."))
    }
    return nodes
  }

  static var recovery: URL { Control.root.appendingPathComponent("deployment.json") }

  private static func pending(_ file: URL, previous: Set<UUID>) throws -> [Node] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let nodes = try recover(from: file)
    guard Set(nodes.compactMap(\.deployment)).isSubset(of: previous) else {
      throw RelayError(
        tr(
          "Сначала восстановите профили предыдущей установки в «Узлах».",
          "Recover the previous profiles in Nodes first."))
    }
    return nodes
  }

  private static func validateRecovery(_ profiles: [Node]) throws {
    guard !profiles.isEmpty, profiles.allSatisfy({ $0.deployment != nil }),
      Set(profiles.map(\.id)).count == profiles.count
    else { throw RelayError("Nest Relay VPS") }
    for group in Dictionary(grouping: profiles, by: \.deployment).values {
      guard group.count == 3, Set(group.map(\.host)).count == 1,
        Set(group.map(\.protocolName)).count == 3
      else { throw RelayError("Nest Relay VPS") }
      for n in group { try n.validate() }
    }
  }

  static func append(_ nodes: [Node], to file: URL, previous: Set<UUID>) throws {
    let all = try pending(file, previous: previous) + nodes
    try validateRecovery(all)
    try ServiceStore.write(JSONEncoder().encode(all), to: file)
  }

  static func recover(from file: URL = recovery) throws -> [Node] {
    let profiles = try JSONDecoder().decode([Node].self, from: Data(contentsOf: file))
    try validateRecovery(profiles)
    return profiles
  }

  static func acknowledge(_ gateway: Gateway) {
    try? Control.store.withLock {
      if let recovered = try? recover(),
        Set(recovered.map(\.id)).isSubset(of: Set(gateway.nodes.map(\.id)))
      {
        try FileManager.default.removeItem(at: recovery)
      }
    }
  }
}

struct VPSJob {
  let request: VPSRequest
  let login: SSHLogin
  let key: SSHServerKey
  let info: VPSInfo
}

enum VPSBatch {
  struct Outcome {
    let nodes: [Node]
    let error: String?
  }

  static func install(_ jobs: [VPSJob]) -> [Outcome] {
    var previous = Set<UUID>()
    return run(jobs) { job in
      // A lost commit response can leave recoverable profiles even after a failure.
      defer { previous.insert(job.request.token) }
      return try job.request.deploy(
        login: job.login, key: job.key, info: job.info, previous: previous)
    }
  }

  static func run<Job>(_ jobs: [Job], deploy: (Job) throws -> [Node]) -> [Outcome] {
    jobs.map { job in
      do {
        return Outcome(nodes: try deploy(job), error: nil)
      } catch {
        let message =
          (error as? RelayError)?.errorDescription
          ?? tr("Не удалось выполнить установку.", "Installation failed.")
        return Outcome(nodes: [], error: message)
      }
    }
  }
}
