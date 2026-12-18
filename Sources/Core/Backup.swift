import CommonCrypto
import CryptoKit
import Foundation

enum Backup {
  // Version 1 fixes PBKDF2-SHA256 at 600,000 rounds. No work factor comes from the file.
  // Authenticated header: magic/version + 16-byte salt. Body: GCM nonce + ciphertext + tag.
  private static let magic = Data("RelayBackup\u{1}".utf8)
  private static let saltSize = 16

  private enum Failure: LocalizedError {
    case password, invalid, encryption

    var errorDescription: String? {
      switch self {
      case .password: return tr("Введите пароль для копии.", "Enter a backup password.")
      case .invalid:
        return tr("Неверный пароль или повреждённая копия.", "Wrong password or invalid backup.")
      case .encryption: return tr("Ошибка шифрования копии.", "Backup encryption failed.")
      }
    }
  }

  static func seal(_ data: Data, password: String) throws -> Data {
    let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    let header = magic + salt
    let key = try deriveKey(password, salt: salt)
    let box = try AES.GCM.seal(data, using: key, authenticating: header)
    guard let combined = box.combined else { throw Failure.encryption }
    return header + combined
  }

  static func open(_ data: Data, password: String) throws -> Data {
    let headerSize = magic.count + saltSize
    guard data.count >= headerSize + 12 + 16, data.starts(with: magic) else {
      throw Failure.invalid
    }
    let header = data.prefix(headerSize)
    let key = try deriveKey(password, salt: header.suffix(saltSize))
    do {
      let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerSize))
      return try AES.GCM.open(box, using: key, authenticating: header)
    } catch {
      throw Failure.invalid
    }
  }

  private static func deriveKey(_ password: String, salt: Data) throws -> SymmetricKey {
    guard !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw Failure.password
    }
    var bytes = Data(count: 32)
    defer { bytes.resetBytes(in: bytes.indices) }
    let status = bytes.withUnsafeMutableBytes { output in
      salt.withUnsafeBytes { input in
        password.withCString { utf8 in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), utf8, password.utf8.count,
            input.bindMemory(to: UInt8.self).baseAddress, input.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
            output.bindMemory(to: UInt8.self).baseAddress, output.count)
        }
      }
    }
    guard status == kCCSuccess else { throw Failure.encryption }
    return SymmetricKey(data: bytes)
  }
}
