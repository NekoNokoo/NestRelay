import Darwin
import Foundation

// Never answer host confirmations, password-change requests or other prompts.
let env = ProcessInfo.processInfo.environment
guard CommandLine.arguments.count == 2, env["SSH_ASKPASS_PROMPT"] == nil,
  let path = env["RELAY_FIFO"], let mode = env["RELAY_PROMPT"]
else { exit(1) }
let prompt = CommandLine.arguments[1]
guard
  (mode == "password" && prompt.hasSuffix("'s password: "))
    || (mode == "paste" && prompt.hasPrefix("Enter passphrase for (stdin)"))
    || (mode == "key" && prompt.hasPrefix("Enter passphrase for key "))
else { exit(1) }

let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
var info = stat()
guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == getuid(),
  (info.st_mode & S_IFMT) == S_IFIFO, unlink(path) == 0
else { exit(1) }
var bytes = [UInt8](repeating: 0, count: 1024)
let count = read(fd, &bytes, bytes.count)
guard count > 0, bytes[count - 1] == 10, write(STDOUT_FILENO, bytes, count) == count
else { exit(1) }
