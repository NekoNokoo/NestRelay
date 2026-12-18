import Foundation

enum RelayLanguage {
  static func russian(_ choice: String?, system: String?) -> Bool {
    switch choice {
    case "auto": return system?.hasPrefix("ru") == true
    case "en": return false
    default: return true
    }
  }
  static var isRussian: Bool {
    russian(
      UserDefaults.standard.string(forKey: "language"), system: Locale.preferredLanguages.first)
  }
  static var locale: Locale { Locale(identifier: isRussian ? "ru_RU" : "en_US") }
  static func bytes(_ raw: Int64, ru: Bool = isRussian) -> String {
    let units =
      ru ? ["Б", "КБ", "МБ", "ГБ", "ТБ", "ПБ", "ЭБ"] : ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
    var value = Double(raw)
    var index = 0
    while abs(value) >= 1000 && index < units.count - 1 {
      value /= 1000
      index += 1
    }
    let style = FloatingPointFormatStyle<Double>.number.locale(
      Locale(identifier: ru ? "ru_RU" : "en_US")
    ).precision(.fractionLength(0...2))
    return value.formatted(style) + " " + units[index]
  }
}

struct RelayEvent {
  let date: Date?
  private let text: String
  init(_ line: String) {
    let parts = line.split(separator: " ", maxSplits: 1)
    if parts.count == 2, let parsed = try? Date(parts[0], strategy: .iso8601) {
      date = parsed
      text = String(parts[1])
    } else {
      date = nil
      text = line
    }
  }

  private static let labels: [String: (String, Bool)] = [
    "Cannot prevent idle sleep": ("Не удалось запретить переход в режим сна", true),
    "TCP probes failed · blocked": ("Нет доступных серверов. Выход заблокирован", true),
    "TCP probes · route selected": ("По результатам проверки выбран доступный маршрут", false),
    "Configuration accepted": ("Настройки применены", false),
    "Configuration rejected": ("Настройки отклонены", true),
    "Route changed": ("Маршрут изменён", false),
    "Engine exited": ("Сетевое ядро завершило работу", true),
    "Engine or tunnel exited": ("Сетевое ядро или туннель завершили работу", true),
    "Engine started": ("Сетевое ядро запущено", false),
    "Engine unavailable. Retrying": ("Сетевое ядро недоступно. Повторный запуск…", true),
    "Service stopped": ("Служба остановлена", false),
  ]
  var warning: Bool { Self.labels[text]?.1 ?? false }
  func message(ru: Bool = RelayLanguage.isRussian) -> String {
    ru ? Self.labels[text]?.0 ?? text : text
  }
}
