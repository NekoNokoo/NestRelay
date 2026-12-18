import CryptoKit
import Foundation

enum RegionalList: String, Codable, CaseIterable {
  case basic = "RegionalBasic"
  case extended = "RegionalExtended"

  var title: String { self == .basic ? tr("Базовый", "Basic") : tr("Расширенный", "Extended") }
  var checksum: String {
    switch self {
    case .basic: return "1d6272815ae64510da88183af28e5eb2c0f1e967bc0f4c5b5608ed64d3fbf1e4"
    case .extended: return "fd0204999ada13df9dbb5d20bb5035b8cd819e0e19fadf734a08b823975dba49"
    }
  }
  private var error: RelayError {
    RelayError(
      tr(
        "Проверка списка российских доменов не пройдена", "Russian domain list failed verification")
    )
  }
  func read(_ data: Data) throws -> [String] {
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard hash == checksum else { throw error }
    let values = try String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map {
      row in
      let domain = String(row.dropFirst(7)).lowercased()
      guard row.hasPrefix("domain:"), domain.contains("."), addressOK(domain),
        domain.last?.isLetter == true
      else { throw error }
      return domain
    }
    guard Set(values).count == values.count else { throw error }
    return values.sorted()
  }

  private static let files = Dictionary(
    uniqueKeysWithValues: allCases.map { item in
      #if SWIFT_PACKAGE
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Resources")
      #else
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
          .deletingLastPathComponent().appendingPathComponent("Resources")
      #endif
      return (
        item,
        Result {
          try item.read(Data(contentsOf: folder.appendingPathComponent(item.rawValue + ".txt")))
        }
      )
    })

  func domains() throws -> [String] {
    guard let result = Self.files[self] else { throw error }
    return try result.get()
  }
}

struct RegionalPolicy: Codable, Equatable {
  let list: RegionalList
  let checksum: String
  var client: UUID?

  init(list: RegionalList, client: UUID? = nil) {
    self.list = list
    self.checksum = list.checksum
    self.client = client
  }
  func domains() throws -> [String] {
    try require(
      checksum == list.checksum,
      tr("Список изменился. Подтвердите его повторно.", "List changed. Review it again."))
    return try list.domains()
  }
}
