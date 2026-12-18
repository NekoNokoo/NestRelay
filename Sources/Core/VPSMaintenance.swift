import Foundation

enum VPSAction: String, CaseIterable {
  case restart, update, reinstall, remove

  var title: String {
    switch self {
    case .restart: return tr("Перезапустить", "Restart")
    case .update: return tr("Обновить", "Update")
    case .reinstall: return tr("Переустановить", "Reinstall")
    case .remove: return tr("Удалить с VPS", "Remove from VPS")
    }
  }
}

enum VPSMaintenance {
  static func perform(action: VPSAction, node: Node, login: SSHLogin, key: SSHServerKey) throws {
    guard let token = node.deployment, node.host == login.host else {
      throw RelayError(tr("Выберите VPS, установленный Nest Relay", "Select a Nest Relay deployment"))
    }
    let reply = try VPSRequest().run(
      script(action: action, token: token), login: login, key: key, timeout: 600)
    guard reply.trimmingCharacters(in: .whitespacesAndNewlines) == "RELAY_DONE" else {
      throw RelayError(tr("Проверьте состояние VPS", "Check VPS status"))
    }
  }

  static func script(action: VPSAction, token: UUID) -> String {
    let operation: String
    switch action {
    case .restart: operation = restart
    case .remove: operation = remove
    case .update, .reinstall: operation = replace
    }
    return #"""
      set -e
      (
      set +x
      set -euo pipefail
      export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
      unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
      export DOCKER_HOST=unix:///var/run/docker.sock
      umask 077
      dir=/opt/relay-vps
      awg=/opt/relay-awg
      unit=/etc/systemd/system/relay-vps.service
      token='\#(token.uuidString)'
      action=\#(action.rawValue)
      [[ $EUID == 0 && -d "$dir" && ! -L "$dir" && -f "$dir/token" && ! -L "$dir/token" ]] || exit 70
      exec 9<"$dir/token"
      flock -w 30 9 || exit 70
      shopt -s nullglob dotglob
      check_files(){
        local path=$1 file
        shift
        [[ -d "$path" && ! -L "$path" ]] || exit 70
        local files=("$path"/*)
        [[ ${#files[@]} == $# ]] || exit 70
        for file; do
          [[ -f "$path/$file" && ! -L "$path/$file" ]] || exit 70
        done
        [[ $(cat "$path/token") == "$token" ]] || exit 70
      }
      check_files "$dir" token committed service xray cert.pem key.pem config.json
      check_files "$awg" token start.sh awg0.conf
      [[ -f "$unit" && ! -L "$unit" ]] || exit 70
      cmp -s "$dir/service" "$unit" || exit 70
      cmp -s "$unit" - <<'RELAY_UNIT' || exit 70
      # \#(token.uuidString)
      \#(VPSRequest().service)
      RELAY_UNIT
      fragment=$(systemctl show -p FragmentPath --value relay-vps.service) || exit 70
      overrides=$(systemctl show -p DropInPaths --value relay-vps.service) || exit 70
      [[ "$fragment" == "$unit" && -z "$overrides" ]] || exit 70
      old=$(docker ps -aq --no-trunc --filter 'name=^/relay-awg$') || exit 89
      [[ "$old" =~ ^[a-f0-9]{64}$ ]] || exit 89
      owner=$(docker inspect --type container -f '{{index .Config.Labels "io.relay.awg"}}' "$old") || exit 89
      [[ "$owner" == "$token" ]] || exit 89
      port=$(awk '/^ListenPort = / {print $3}' "$awg/awg0.conf")
      [[ "$port" =~ ^[1-9][0-9]{0,4}$ && "$port" -le 65535 ]] || exit 89
      ready(){
        for i in {1..30}; do
          if docker exec "$1" test -f /run/ready && [[ $(docker exec "$1" awg show awg0 listen-port) == "$port" ]]; then
            systemctl is-active --quiet relay-vps.service || exit 69
            return 0
          fi
          sleep 0.5
        done
        exit 88
      }
      \#(operation)
      ) </dev/null >&2
      echo RELAY_DONE
      """#
  }

  private static let restart = #"""
    systemctl restart relay-vps.service || exit 69
    docker restart "$old" || exit 88
    ready "$old"
    """#

  private static let remove = #"""
    undo(){
      trap - EXIT HUP TERM INT
      if [[ ! -e "$unit" ]]; then cp -n "$dir/service" "$unit"; chmod 644 "$unit"; fi
      systemctl daemon-reload
      systemctl enable --now relay-vps.service
      docker start "$old"
    }
    trap undo EXIT
    trap 'exit 72' HUP TERM INT
    systemctl disable --now relay-vps.service || exit 72
    rm -- "$unit"
    systemctl daemon-reload
    docker rm -f "$old" || exit 89
    trap - EXIT HUP TERM INT
    rm -- "$awg"/{awg0.conf,start.sh,token}
    rm -- "$dir"/{key.pem,cert.pem,config.json,xray,service,committed,token}
    rmdir "$awg" "$dir"
    """#

  private static let replace = #"""
    image=\#(Amnezia.image)
    work=$(mktemp -d "$dir/stage.XXXXXXXX")
    cleanup(){
      rm -f -- "$work"/{xray,xray.zip,previous}
      rmdir "$work"
    }
    trap cleanup EXIT
    trap 'exit 72' HUP INT TERM
    cd "$work"
    \#(VPSRequest.xrayDownload)
    docker pull "$image" || exit 87
    if [[ "$action" == update ]] && cmp -s xray "$dir/xray" &&
       [[ $(docker inspect --type container -f '{{.Config.Image}}' "$old") == "$image" ]]; then
      ready "$old"
      exit 0
    fi
    new=''
    undo(){
      trap - EXIT HUP INT TERM
      set +e
      if [[ "$new" =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$new"; fi
      docker rename "$old" relay-awg
      docker start "$old"
      if [[ -f previous ]]; then
        mv -f previous "$dir/xray" || exit 72
        systemctl restart relay-vps.service
      fi
      cleanup
    }
    trap undo EXIT
    docker stop "$old"
    docker rename "$old" "relay-awg-$token"
    new=$(docker create --log-driver none --name relay-awg --label "io.relay.awg=$token" \
      --restart unless-stopped --cap-drop ALL --cap-add NET_ADMIN --cap-add NET_RAW \
      --security-opt no-new-privileges --device /dev/net/tun --read-only --tmpfs /run \
      --sysctl net.ipv4.ip_forward=1 --mount "type=bind,src=$awg,dst=/relay,readonly" \
      -p "$port:$port/udp" "$image" bash /relay/start.sh) || exit 88
    [[ "$new" =~ ^[a-f0-9]{64}$ ]] || exit 88
    docker start "$new" || exit 88
    ln "$dir/xray" previous
    mv xray "$dir/xray"
    systemctl restart relay-vps.service || exit 69
    ready "$new"
    docker rm "$old" || exit 89
    trap - EXIT HUP INT TERM
    cleanup
    """#
}
