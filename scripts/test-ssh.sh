#!/bin/bash
# Run with PYTHON pointing to a Python 3 environment containing asyncssh and bcrypt.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
tmp=$(mktemp -d "/private/tmp/relay ssh.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

func check() throws {
  let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let port = Int(readLine()!)!
  let secret = readLine()!
  let passphrase = readLine()!
  var login = SSHLogin(host: "127.0.0.1", port: port, user: "root", key: nil, secret: secret, sudoPassword: "")
  let key = try SSH.scan(host: login.host, port: port, root: root)
  precondition(!key.trusted && key.fingerprint == readLine()!)
  try SSH.trust(key, root: root)
  let again = try SSH.scan(host: login.host, port: port, root: root)
  precondition(again.trusted)
  let script = String(repeating: "#abcdefghij\n", count: 8000) + "echo done"
  func execute(_ text: String, _ timeout: TimeInterval = 6) throws -> String {
    try SSH.execute(login, key: key, script: text, timeout: timeout, root: root)
  }
  func success() throws {
    let reply = try execute(script)
    precondition(reply == "done\n")
  }
  func failure(_ script: String, _ code: String, _ timeout: TimeInterval = 5) {
    do {
      _ = try execute(script, timeout)
      fatalError("Unexpected SSH success")
    } catch {
      let text = error.localizedDescription
      precondition(text.contains(code) && !text.contains("sensitive"), "Unexpected SSH error: " + text)
    }
  }
  try success()
  failure("echo sensitive; echo sensitive >&2; exit 48", "48")
  login.secret = "wrong"
  failure(script, "255")
  login.key = .file(root.appendingPathComponent("client key"))
  failure(script, "255")
  login.secret = passphrase
  try success()
  let encrypted = try String(contentsOf:root.appendingPathComponent("client key"),encoding:.utf8)
  login.key = .pasted(try PastedSSHKey(encrypted.replacingOccurrences(of:"\n",with:"\r\n")))
  try success()
  login.secret = "wrong"
  failure(script,"SSH")
  login.secret = ""
  login.key = .pasted(try PastedSSHKey(String(contentsOf:root.appendingPathComponent("plain"),encoding:.utf8)))
  try success()
  login.key = nil
  login.secret = secret
  login.user = "deploy"
  try success()
  login.sudoPassword = "bad"
  failure(script, "1")
  login.sudoPassword = "$'\\* ok "
  try success()
  login.user = "nopasswd"
  login.sudoPassword = "exit 79"
  try success()
  failure("sleep 2", "SSH", 0.5)
}

do { try check() }
catch { print(error.localizedDescription); exit(1) }
SWIFT
swiftc -module-cache-path .cache/modules Sources/AskPass/main.swift -o "$tmp/RelayAskPass"
swiftc -module-cache-path .cache/modules Sources/Core/*.swift "$tmp/main.swift" -o "$tmp/check"
cd "$tmp"
# No local privilege escalation. Simulate only the sudo policy on the test peer.
cat > sudo <<'STUB'
#!/bin/bash
case "$1" in
  -S) [[ "$USER" == nopasswd ]] && exit 0
      IFS= read -r pw && [[ "$pw" == "\$'\\* ok " ]] ;;
  -n) shift 2; exec "$@" ;;
  *) exit 99 ;;
esac
STUB
chmod 700 sudo
"${PYTHON:-python3}" - <<'PY'
import asyncio, asyncssh, os, secrets, sys
password, phrase = secrets.token_hex(32), secrets.token_hex(32)
host = asyncssh.generate_private_key('ssh-ed25519')
key = asyncssh.generate_private_key('ssh-ed25519')
key.write_private_key("client key", passphrase=phrase)
key.write_private_key("plain")
class Server(asyncssh.SSHServer):
    def password_auth_supported(self): return True
    def public_key_auth_supported(self): return True
    def validate_password(self, user, candidate): return candidate == password
    def validate_public_key(self, user, candidate): return candidate == key.convert_to_public()

async def handle(proc):
    env = {"PATH": os.getcwd() + ":/bin:/usr/bin", "USER": proc.get_extra_info('username')}
    assert password not in proc.command and phrase not in proc.command
    child = await asyncio.create_subprocess_exec("/bin/bash", "-c", proc.command,
        env=env, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE)
    out, err = await child.communicate((await proc.stdin.read()).encode())
    proc.stdout.write(out.decode())
    proc.stderr.write(err.decode())
    proc.exit(child.returncode)

async def main():
    async with await asyncssh.create_server(Server, "127.0.0.1", 0,
            server_host_keys=[host], process_factory=handle) as server:
        check = await asyncio.create_subprocess_exec("./check", stdin=asyncio.subprocess.PIPE)
        await check.communicate(f"{server.get_port()}\n{password}\n{phrase}\n{host.get_fingerprint()}\n".encode())
        if check.returncode: sys.exit(1)
asyncio.run(main())
print("Loopback SSH OK")
PY
