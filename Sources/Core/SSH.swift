import CryptoKit
import Darwin
import Foundation

struct PastedSSHKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  let data: Data
  var description: String { "<SSH private key>" }
  var debugDescription: String { description }

  init(_ text: String) throws {
    let invalid = RelayError(
      tr(
        "Скопируйте один закрытый ключ SSH целиком, включая строки BEGIN и END.",
        "Copy one complete SSH private key including its BEGIN and END lines."))
    guard text.utf8.count <= 131072, !text.utf8.contains(0) else { throw invalid }
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n"
    )
    .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
    let labels = [
      "OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY",
      "ENCRYPTED PRIVATE KEY",
    ]
    guard lines.count >= 3,
      let label = labels.first(where: { lines.first == "-----BEGIN " + $0 + "-----" }),
      lines.last == "-----END " + label + "-----"
    else { throw invalid }
    let body = lines.dropFirst().dropLast()
    guard body.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
      !body.contains(where: { $0.contains("-----BEGIN") || $0.contains("-----END") })
    else { throw invalid }
    // The system OpenSSH parser verifies the key itself and decrypts it if needed.
    data = Data((lines.joined(separator: "\n") + "\n").utf8)
  }
}

enum SSHIdentity: Sendable {
  case file(URL)
  case pasted(PastedSSHKey)
}

struct SSHLogin {
  var host: String
  var port: Int
  var user: String
  var key: SSHIdentity?
  var secret: String
  var sudoPassword: String
}

struct SSHServerKey: Equatable {
  let host: String
  let port: Int
  let fingerprint: String
  let trusted: Bool
  fileprivate let line: Data

  fileprivate func file(in root: URL) -> URL {
    let hash = SHA256.hash(data: Data("[\(host)]:\(port)".utf8))
    return root.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined())
  }
}

enum SSH {
  private static var changed: RelayError {
    RelayError(
      tr(
        "Ключ SSH сервера изменился. Подключение остановлено.",
        "SSH server key changed. Connection stopped."))
  }

  private static func validate(_ host: String, _ port: Int) throws {
    try require(
      !host.utf8.contains(0) && addressOK(host) && (1...65535).contains(port),
      tr("Проверьте адрес и порт SSH.", "Check the SSH address and port."))
  }

  static func scan(host: String, port: Int, root: URL = Control.root) throws -> SSHServerKey {
    try validate(host, port)
    let lines = try run(
      "/usr/bin/ssh-keyscan",
      ["-T", "6", "-t", "ed25519,ecdsa,rsa", "-p", String(port), host],
      timeout: 12)
    return try parse(lines, host: host, port: port, root: root)
  }

  static func parse(_ output: String, host: String, port: Int, root: URL) throws -> SSHServerKey {
    try validate(host, port)
    let records = output.split(separator: "\n").map { $0.split(separator: " ") }
    for type in [
      "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384",
      "ecdsa-sha2-nistp521", "ssh-rsa",
    ] {
      guard let record = records.first(where: { $0.count == 3 && $0[1] == type }),
        let blob = Data(base64Encoded: String(record[2])),
        blob.starts(with: [0, 0, 0, UInt8(type.utf8.count)] + type.utf8)
      else { continue }
      let digest = Data(SHA256.hash(data: blob)).base64EncodedString().dropLast()
      let line = Data("relay \(type) \(blob.base64EncodedString())\n".utf8)
      let key = SSHServerKey(
        host: host.lowercased(), port: port, fingerprint: "SHA256:" + digest,
        trusted: false, line: line)
      let file = key.file(in: directory(root))
      if !FileManager.default.fileExists(atPath: file.path) { return key }
      guard try Data(contentsOf: file) == line else { throw changed }
      return SSHServerKey(
        host: key.host, port: port, fingerprint: key.fingerprint,
        trusted: true, line: line)
    }
    throw RelayError(tr("Не получен открытый ключ SSH.", "Could not obtain an SSH host key."))
  }

  private static func directory(_ root: URL) -> URL { root.appendingPathComponent("ssh") }

  static func trust(_ key: SSHServerKey, root: URL = Control.root) throws {
    let store = ServiceStore(root: directory(root))
    try store.prepare()
    try store.withLock {
      let file = key.file(in: store.root)
      if FileManager.default.fileExists(atPath: file.path) {
        guard try Data(contentsOf: file) == key.line else { throw changed }
      } else {
        try ServiceStore.write(key.line, to: file)
      }
    }
  }

  static func execute(
    _ login: SSHLogin, key: SSHServerKey, script: String,
    timeout: TimeInterval, root: URL = Control.root
  ) throws -> String {
    try validate(login.host, login.port)
    guard login.host.lowercased() == key.host && login.port == key.port,
      login.user.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}\z"#, options: .regularExpression)
        != nil,
      login.key != nil || !login.secret.isEmpty,
      [login.secret, login.sudoPassword].allSatisfy({
        $0.utf8.count <= 1023 && !$0.utf8.contains(where: { [0, 10, 13].contains($0) })
      })
    else { throw RelayError(tr("Проверьте данные SSH.", "Check SSH credentials.")) }

    let file = key.file(in: directory(root))
    guard (try? Data(contentsOf: file)) == key.line else {
      throw RelayError(tr("Подтвердите ключ сервера SSH.", "Confirm the SSH server key."))
    }

    let options = [
      "GlobalKnownHostsFile=/dev/null", "UserKnownHostsFile=\"\(file.path)\"",
      "HostKeyAlias=relay", "StrictHostKeyChecking=yes", "UpdateHostKeys=no",
      "IdentityFile=none", "UseKeychain=no", "ForwardAgent=no",
      "NumberOfPasswordPrompts=1", "ConnectTimeout=10",
      "PreferredAuthentications=" + (login.key == nil ? "password" : "publickey"),
    ]
    var args = ["-F", "/dev/null", "-T", "-p", String(login.port), "-l", login.user]
    args += options.flatMap { ["-o", $0] }
    if case .pasted = login.key {
      args += ["-o", "IdentitiesOnly=no", "-o", "BatchMode=yes"]
    } else {
      args += ["-o", "IdentityAgent=none", "-o", "IdentitiesOnly=yes"]
    }
    if case .file(let identity) = login.key {
      guard identity.isFileURL, !identity.path.contains("%"), !identity.path.contains("${"),
        !identity.path.utf8.contains(0), FileManager.default.isReadableFile(atPath: identity.path)
      else { throw RelayError(tr("Проверьте файл ключа SSH.", "Check the SSH key file.")) }
      args += ["-i", identity.path]
    }

    var command = "/bin/bash -s"
    var payload = script + "\n"
    if login.user != "root" {
      command = "sudo -n -- /bin/bash -s"
      if !login.sudoPassword.isEmpty {
        // Only a single line enters sudo's validation pipe. NOPASSWD cannot leak it
        // to bash, and password retries cannot read any part of the script.
        command =
          #"/bin/bash -c 'IFS= read -r pw || exit 1; printf "%s\n" "$pw" | sudo -S -p "" -v || exit 1; unset pw; sudo -n -- /bin/bash -s; exit $?'"#
        payload = login.sudoPassword + "\n" + payload
      }
    }

    // A FIFO stores no bytes on disk. Keep its writer alive only for this invocation.
    let session = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: session, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: session) }
    let fifo = session.appendingPathComponent("prompt").path
    guard mkfifo(fifo, 0o600) == 0 else { throw POSIXError(.EACCES) }
    let fd = open(fifo, O_RDWR | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    defer { close(fd) }
    let secret = Data((login.secret + "\n").utf8)
    guard secret.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == secret.count
    else { throw POSIXError(.EIO) }
    let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(
      "RelayAskPass")
    let env = [
      "SSH_ASKPASS": helper.path, "SSH_ASKPASS_REQUIRE": "force", "RELAY_FIFO": fifo,
      "RELAY_PROMPT": login.key == nil ? "password" : "key",
    ]
    if case .pasted(let identity) = login.key {
      // Only this private agent can sign for this connection. Never add to the user's agent.
      let agent = Process()
      let socket = session.appendingPathComponent("a").path
      agent.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
      agent.arguments = ["-D", "-t", "45", "-a", socket]
      agent.environment = [:]
      agent.standardInput = FileHandle.nullDevice
      agent.standardOutput = FileHandle.nullDevice
      agent.standardError = FileHandle.nullDevice
      try agent.run()
      defer {
        if agent.isRunning { agent.terminate() }
        agent.waitUntilExit()
      }
      let deadline = ProcessInfo.processInfo.systemUptime + 3
      while agent.isRunning && !FileManager.default.fileExists(atPath: socket)
        && ProcessInfo.processInfo.systemUptime < deadline
      { usleep(10000) }
      guard agent.isRunning, FileManager.default.fileExists(atPath: socket) else {
        throw RelayError(
          tr(
            "Не удалось запустить временный агент SSH.", "Could not start the temporary SSH agent.")
        )
      }
      var addEnv = env
      addEnv["RELAY_PROMPT"] = "paste"
      addEnv["SSH_AUTH_SOCK"] = socket
      addEnv["APPLE_SSH_ADD_BEHAVIOR"] = "openssh"
      do {
        _ = try run(
          "/usr/bin/ssh-add", ["-q", "-k", "-t", "45", "-"], timeout: 10, input: identity.data,
          environment: addEnv)
      } catch {
        throw RelayError(
          tr(
            "Проверьте закрытый ключ SSH и его парольную фразу.",
            "Check the SSH private key and its passphrase."))
      }
      return try run(
        "/usr/bin/ssh", args + [key.host, command], timeout: timeout, input: Data(payload.utf8),
        environment: ["SSH_AUTH_SOCK": socket])
    }
    return try run(
      "/usr/bin/ssh", args + [key.host, command], timeout: timeout,
      input: Data(payload.utf8), environment: env)
  }

  // Match only known diagnostics. Never interpolate untrusted server output.
  static func failure(code: Int32, stderr: String) -> RelayError {
    let message = stderr.lowercased()
    let reason: String
    if code == 255 && message.contains("host key verification failed") {
      reason = tr(
        "Ключ SSH не подтверждён. Сверьте отпечаток с консолью VPS.",
        "SSH host key verification failed. Verify the fingerprint in the VPS console.")
    } else if code == 255 && message.contains("permission denied") {
      reason = tr(
        "SSH отклонил вход. Проверьте логин, пароль или ключ и разрешённый способ входа.",
        "SSH login denied. Check user, password or key and allowed authentication methods.")
    } else if message.contains("could not resolve hostname") || message.contains("getaddrinfo") {
      reason = tr("Проверьте имя сервера SSH и DNS.", "Check the SSH hostname and DNS.")
    } else if code == 255 && message.contains("connection refused") {
      reason = tr(
        "Сервер отклонил соединение. Проверьте порт и службу SSH.",
        "Connection refused. Check the SSH port and service.")
    } else if code == 255 && message.contains("timed out") {
      reason = tr(
        "Сервер SSH не ответил за отведённое время. Проверьте порт и брандмауэр.",
        "SSH timed out. Check the port and firewall.")
    } else if code == 255 {
      reason = tr(
        "Связь по SSH не установлена или прервана. Проверьте сеть и службу SSH.",
        "SSH connection failed or dropped. Check network and SSH service.")
    } else if message.contains("sudo:") {
      reason = tr(
        "Ошибка sudo. Проверьте пароль и права на выполнение команды без терминала.",
        "Check the sudo password and permission to run commands without a terminal.")
    } else {
      reason = tr(
        "Команда SSH завершилась с ошибкой. Проверьте журнал службы на VPS перед повтором.",
        "SSH command failed. Check service logs on the VPS before retrying.")
    }
    return RelayError(reason + tr(" (код \(code))", " (code \(code))"))
  }

  private static func run(
    _ path: String, _ args: [String], timeout: TimeInterval,
    input: Data = Data(), environment: [String: String] = [:]
  ) throws -> String {
    let process = Process()
    let stdin = Pipe()
    let stdout = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.environment = environment
    process.standardInput = stdin
    process.standardOutput = stdout
    let stderr = Pipe()
    process.standardError = stderr
    let errors = stderr.fileHandleForReading
    let reader = stdout.fileHandleForReading
    let writer = stdin.fileHandleForWriting
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
      fcntl(writer.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
      fcntl(errors.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
      fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0
    else { throw POSIXError(.EIO) }
    try process.run()
    defer {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      process.waitUntilExit()
    }

    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    var offset = 0
    var eof = false
    var errorEOF = false
    var diagnostic = Data()
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    // Pump all pipes concurrently so large scripts, early exits and noisy peers
    // cannot block the timeout or raise SIGPIPE in the application.
    while !eof || !errorEOF || process.isRunning {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw RelayError(tr("Время ожидания SSH истекло.", "SSH timed out."))
      }
      if offset < input.count {
        let count = input.withUnsafeBytes {
          write(writer.fileDescriptor, $0.baseAddress! + offset, input.count - offset)
        }
        if count > 0 { offset += count }
        if count < 0 && errno == EPIPE { offset = input.count }
      }
      if offset == input.count {
        try? writer.close()
        offset += 1
      }
      let received = read(errors.fileDescriptor, &buffer, buffer.count)
      if received > 0 {
        // Drain even after the cap, so verbose remote processes cannot block.
        diagnostic.append(buffer, count: min(received, 16 * 1024 - diagnostic.count))
      } else if received == 0 {
        errorEOF = true
      }
      let count = read(reader.fileDescriptor, &buffer, buffer.count)
      if count > 0 {
        guard output.count + count <= 1024 * 1024 else { throw POSIXError(.EFBIG) }
        output.append(buffer, count: count)
      } else {
        if count == 0 { eof = true }
        if received <= 0 { usleep(10_000) }
      }
    }
    let code = process.terminationStatus
    guard process.terminationReason == .exit else {
      throw RelayError(tr("Процесс SSH прерван сигналом \(code).", "SSH terminated by signal \(code)."))
    }
    guard code == 0 else {
      throw failure(code: code, stderr: String(decoding: diagnostic, as: UTF8.self))
    }
    return String(decoding: output, as: UTF8.self)
  }
}
