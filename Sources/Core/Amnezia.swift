import Foundation

enum Amnezia {
  static let requirements = tr(
    "AmneziaWG 3.1.20261116 требует VPS amd64, TUN и Docker. Контейнер relay-awg публикует порт UDP через правила Docker. Возможен обход UFW. Выход только IPv4.",
    "AmneziaWG 3.1.20261116 requires an amd64 VPS, TUN and Docker. The relay-awg container publishes a UDP port via Docker rules which may bypass UFW. IPv4 egress only."
  )
  static let image =
    "amneziavpn/amneziawg-go@sha256:e6ac67745f024e3e41a4897b8e72f090cd15c375e42c7e3e6f9c981e057edafd"
  private static var invalid: RelayError {
    RelayError(tr("Некорректные параметры AmneziaWG 3.1", "Invalid AmneziaWG 3.1 parameters"))
  }

  private static func shared(seed: Int, protection: String) -> String {
    let headers = (0..<4).map { index in
      let start = seed + 1_000_000_000 * index
      return "H\(index + 1) = \(start)-\(start + 999)"
    }.joined(separator: "\n")
    return """
      S1 = 16
      S2 = 16
      S3 = 16
      S4 = 16
      \(headers)
      HeaderProtectionKey = \(protection)
      ContentPaddingAddition = 1-48
      RandomTrailers = 1
      """
  }

  // Never import directives from the remote server. It supplies only fixed-size keys and a seed.
  static func profile(output: String, host: String, port: Int) throws -> String {
    guard !host.utf8.contains(0), addressOK(host), (1...65535).contains(port),
      output.utf8.count <= 256
    else { throw invalid }
    var parts = output.components(separatedBy: "\n")
    if parts.last == "" { parts.removeLast() }
    guard parts.count == 6, parts[0] == "RELAY_AWG_31", let seed = Int(parts[5]),
      String(seed) == parts[5], (100_000...999_998_999).contains(seed),
      Set(parts[1...4]).count == 4
    else { throw invalid }
    for key in parts[1...4] {
      guard let data = Data(base64Encoded: key), data.count == 32,
        data.contains(where: { $0 != 0 }),
        data.base64EncodedString() == key
      else { throw invalid }
    }
    let endpoint = host.contains(":") ? "[\(host)]" : host
    return """
      [Interface]
      Address = 10.252.42.2/32
      DNS = 1.1.1.1
      MTU = 1280
      PrivateKey = \(parts[1])
      Jc = 5
      Jmin = 50
      Jmax = 1000
      \(shared(seed: seed, protection: parts[4]))

      [Peer]
      PublicKey = \(parts[2])
      PresharedKey = \(parts[3])
      AllowedIPs = 0.0.0.0/0, ::/0
      Endpoint = \(endpoint):\(port)
      PersistentKeepalive = 25

      """
  }

  private static let context = """
    unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
    export DOCKER_HOST=unix:///var/run/docker.sock
    dir=/opt/relay-awg
    """

  private static let checkDocker = #"""
    [[ -S /var/run/docker.sock ]] || exit 84
    containers=$(docker ps -a --format '{{.Names}} {{.Image}}') || exit 84
    if grep -Eiq '(^relay-awg |amnezia|wireguard)' <<< "$containers"; then exit 82; fi
    """#

  static func preflight(port: Int, installDocker: Bool = false) throws -> String {
    guard (1...65535).contains(port) else { throw invalid }
    return #"""
      (
      \#(context)
      [[ $(uname -m) == x86_64 ]] || exit 80
      [[ -c /dev/net/tun ]] || exit 81
      [[ ! -e "$dir" && ! -L "$dir" && ! -e /etc/amnezia && ! -e /opt/amnezia ]] || exit 82
      sockets=$(ss -H -uan 'sport = :\#(port)') || exit 85
      [[ -z "$sockets" ]] || exit 85
      if command -v docker >/dev/null; then
        \#(checkDocker)
      else
        \#(installDocker ? "command -v apt-get >/dev/null || exit 83" : "exit 83")
        [[ ! -e /etc/docker && ! -e /var/lib/docker && ! -e /var/run/docker.sock ]] || exit 84
      fi
      ) </dev/null || exit $?
      """#
  }

  private static let dockerSetup = #"""
    if ! command -v docker >/dev/null; then
      umask 022
      export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
      apt-get update >&2 || exit 86
      apt-get install --no-install-recommends --no-remove -y docker.io >&2 || exit 86
      \#(checkDocker)
    fi
    """#

  // The server runs in its own network namespace. No host modules or host forwarding rules.
  private static let startup = #"""
    set -eu
    amneziawg-go -f awg0 &
    pid=$!
    for i in {1..50}; do
      [[ ! -S /var/run/amneziawg/awg0.sock ]] || break
      kill -0 "$pid"
      sleep 0.1
    done
    awg setconf awg0 /relay/awg0.conf
    ip addr add 10.252.42.1/24 dev awg0
    iptables -A INPUT -i awg0 -j DROP
    iptables -P FORWARD DROP
    for net in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.168.0.0/16 198.18.0.0/15 224.0.0.0/3; do
      iptables -A FORWARD -i awg0 -d "$net" -j DROP
    done
    iptables -A FORWARD -i awg0 -o eth0 -s 10.252.42.2/32 -j ACCEPT
    iptables -A FORWARD -i eth0 -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    iptables -t nat -A POSTROUTING -o eth0 -s 10.252.42.2/32 -j MASQUERADE
    ip link set awg0 mtu 1280 up
    touch /run/ready
    wait "$pid"
    """#

  private static let cleanup = #"""
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then exit 0; fi
    [[ -d "$dir" && ! -L "$dir" && ! -L "$dir/token" && -f "$dir/token" ]] || exit 89
    [[ "$(cat "$dir/token")" == "$token" ]] || exit 89
    id=$(docker ps -aq --no-trunc --filter 'name=^/relay-awg$') || exit 89
    if [[ -n "$id" ]]; then
      owner=$(docker inspect --type container -f '{{index .Config.Labels "io.relay.awg"}}' "$id") || exit 89
      [[ "$owner" == "$token" ]] || exit 89
      docker rm -f "$id" >/dev/null || exit 89
    fi
    rm -f -- "$dir/awg0.conf" "$dir/start.sh" || exit 89
    # Keep the ownership marker if another file prevents complete rollback.
    shopt -s dotglob nullglob
    remaining=("$dir"/*)
    [[ ${#remaining[@]} == 1 ]] || exit 89
    rm -f -- "$dir/token" || exit 89
    rmdir -- "$dir" || exit 89
    """#

  static func rollback(token: String) throws -> String {
    guard token.utf8.count == 36, UUID(uuidString: token)?.uuidString == token.uppercased()
    else { throw invalid }
    return """
      (
      \(context)
      token=\(token)
      \(cleanup)
      ) </dev/null || exit $?
      """
  }

  static func install(port: Int, token: String, installDocker: Bool = false) throws -> String {
    let undo = try rollback(token: token)
    let check = try preflight(port: port, installDocker: installDocker)
    let seed = Int.random(in: 100_000...999_998_999)
    return #"""
      (
      set +x
      set -uo pipefail
      \#(check)
      \#(context)
      \#(installDocker ? dockerSetup : "")
      image=\#(image)
      docker pull "$image" >&2 || exit 87
      umask 077
      mkdir -m 700 "$dir" || exit 82
      printf '%s\n' '\#(token)' >"$dir/token" || exit 88
      undo_install() {
        \#(undo)
      }
      trap 'undo_install' EXIT
      trap 'exit 88' HUP INT TERM
      cat >"$dir/start.sh" <<'RELAY_START' || exit 88
      \#(startup)
      RELAY_START
      keys=$(docker run --rm --log-driver none --network none --cap-drop ALL --read-only \
        --security-opt no-new-privileges --mount "type=bind,src=$dir,dst=/relay" "$image" bash -ec '
      umask 077
      server=$(awg genkey)
      client=$(awg genkey)
      psk=$(awg genpsk)
      protection=$(awg genkey)
      serverPub=$(awg pubkey <<< "$server")
      clientPub=$(awg pubkey <<< "$client")
      cat >/relay/awg0.conf <<RELAY_SERVER
      [Interface]
      PrivateKey = $server
      ListenPort = \#(port)
      \#(shared(seed: seed, protection: "$protection"))

      [Peer]
      PublicKey = $clientPub
      PresharedKey = $psk
      AllowedIPs = 10.252.42.2/32
      RELAY_SERVER
      printf "%s\n" "$client" "$serverPub" "$psk" "$protection"
      ') || exit 88
      id=$(docker run -d --log-driver none --name relay-awg --label io.relay.awg=\#(token) \
        --restart unless-stopped --cap-drop ALL --cap-add NET_ADMIN --cap-add NET_RAW \
        --security-opt no-new-privileges --device /dev/net/tun --read-only --tmpfs /run \
        --sysctl net.ipv4.ip_forward=1 --mount "type=bind,src=$dir,dst=/relay,readonly" \
        -p \#(port):\#(port)/udp "$image" bash /relay/start.sh) || exit 88
      for i in {1..30}; do
        if docker exec "$id" test -f /run/ready && [[ $(docker exec "$id" awg show awg0 listen-port) == \#(port) ]]; then
          printf 'RELAY_AWG_31\n%s\n\#(seed)\n' "$keys" || exit 88
          trap - EXIT HUP INT TERM
          exit 0
        fi
        sleep 0.5
      done
      exit 88
      ) </dev/null || exit $?
      """#
  }
}
