import SwiftUI
import UserNotifications

struct Preferences: View {
  @EnvironmentObject var model: Dashboard
  @AppStorage("language") private var language = "ru"
  @AppStorage("appearance") private var appearance = "auto"
  @AppStorage("notifications") private var notifications = false
  @State private var password = ""
  @State private var info = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Panel(tr("Интерфейс", "Interface"), "paintbrush") {
          Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
            GridRow {
              Text(tr("Язык", "Language"))
              Picker(tr("Язык", "Language"), selection: $language) {
                Text("Русский").tag("ru")
                Text("English").tag("en")
                Text(tr("Как в macOS", "Use macOS")).tag("auto")
              }
            }
            GridRow {
              Text(tr("Тема", "Appearance"))
              Picker(tr("Тема", "Appearance"), selection: $appearance) {
                Text(tr("Светлая", "Light")).tag("light")
                Text(tr("Тёмная", "Dark")).tag("dark")
                Text(tr("Как в macOS", "Use macOS")).tag("auto")
              }
            }
          }
          .labelsHidden().pickerStyle(.segmented)
        }
        service
        backup
        about
      }
      .font(DS.body)
    }
  }

  private var service: some View {
    Panel(tr("Работа службы", "Service"), "power") {
      Toggle(
        tr("Не давать Mac засыпать при питании от сети", "Prevent idle sleep on AC power"),
        isOn: $model.draft.preventSleep
      )
      .toggleStyle(RelaySwitchStyle())
      Toggle(
        tr(
          "Уведомлять о смене маршрута и остановке службы", "Notify on route change or service stop"
        ),
        isOn: $notifications
      )
      .toggleStyle(RelaySwitchStyle())
      .onChange(of: notifications) { _, on in
        guard on else { return }
        Task {
          let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert])
          if allowed != true {
            notifications = false
            model.issue = tr("Разрешите уведомления в macOS", "Allow notifications in macOS")
          }
        }
      }
      Text(
        tr(
          "После запуска служба включается при каждом входе в macOS, пока вы её не остановите. Уведомления приходят, пока открыто приложение Nest Relay.",
          "Once started, the service runs at login until you stop it. Notifications require the Nest Relay app to be open."
        )
      ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var backup: some View {
    Panel(tr("Резервная копия черновика", "Draft backup"), "lock.shield") {
      Text(
        tr(
          "Копия содержит ключи и UUID. Для восстановления нужен тот же пароль. Копия заменит текущий черновик.",
          "Backups include keys and UUIDs. Restoring requires the original password and replaces the current draft."
        )
      ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          passwordField.frame(minWidth: 180)
          backupButtons
        }
        VStack(alignment: .leading, spacing: 12) {
          passwordField
          backupButtons
        }
      }
      if !info.isEmpty {
        Label(info, systemImage: "checkmark.circle").font(DS.caption).foregroundStyle(DS.ok)
      }
      Divider()
      HStack(spacing: 16) {
        Text(
          tr(
            "JSON для просмотра содержит адреса серверов.",
            "The JSON file is for review and includes server addresses."
          )
        ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button(tr("Экспорт без секретов", "Export without secrets")) { export(false) }
          .buttonStyle(DSButtonStyle(primary: false))
      }
    }
  }

  private var passwordField: some View {
    SecureField(tr("Пароль копии", "Backup password"), text: $password)
      .textFieldStyle(.roundedBorder)
      .onChange(of: password) { _, value in if !value.isEmpty { info = "" } }
  }

  private var backupButtons: some View {
    HStack(spacing: 8) {
      Button(tr("Зашифровать и сохранить", "Encrypt and save")) { export(true) }
        .buttonStyle(DSButtonStyle(primary: true))
      Button(tr("Восстановить", "Restore")) { restore() }
        .buttonStyle(DSButtonStyle(primary: false))
    }.disabled(password.isEmpty)
  }

  private var about: some View {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    return Panel("Nest Relay \(version ?? "0.5.0") · arm64", "info.circle") {
      HStack(spacing: 16) {
        Text("Xray-core 26.11.9 · MPL 2.0").font(DS.mono)
        Spacer()
        Menu(tr("Лицензии", "Licenses")) {
          license("Xray-core", file: "Xray-LICENSE")
          license(tr("Библиотеки Go", "Go libraries"), file: "Go-Licenses.txt")
          license("Manrope", file: "OFL-Manrope.txt")
          license("JetBrains Mono", file: "OFL-JetBrainsMono.txt")
        }.fixedSize()
      }
    }
  }

  private func license(_ title: String, file: String) -> some View {
    Button(title) {
      guard let url = Bundle.main.url(forResource: file, withExtension: nil),
        NSWorkspace.shared.open(url)
      else {
        model.issue = tr("Не удалось открыть лицензию", "Could not open license") + " · " + title
        return
      }
    }
  }

  func export(_ encrypted: Bool) {
    let p = NSSavePanel()
    p.nameFieldStringValue = encrypted ? "Relay.backup" : "Relay.json"
    guard p.runModal() == .OK, let url = p.url else { return }
    let g = model.draft
    let key = password
    model.perform({
      let raw = try JSONEncoder().encode(g)
      let data: Data
      if encrypted {
        data = try Backup.seal(raw, password: key)
      } else {
        var obj = try JSONSerialization.jsonObject(with: raw) as! JSON
        for k in ["privateKey", "publicKey", "sid"] { obj[k] = nil }
        for k in ["clients", "nodes"] {
          obj[k] = (obj[k] as? [JSON])?.map { row in
            row.filter {
              !["user", "key", "sid", "spider", "path", "proxy", "hysteria", "amnezia"].contains(
                $0.key)
            }
          }
        }
        obj["path"] = nil
        data = try JSONSerialization.data(
          withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
      }
      try ServiceStore.write(data, to: url)
    }) {
      password = ""
      info = tr("Файл сохранён", "File saved")
    }
  }
  func restore() {
    let p = NSOpenPanel()
    guard p.runModal() == .OK, let url = p.url else { return }
    let key = password
    model.perform({
      try require(
        (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) < 16_777_216,
        tr("Выберите файл копии меньше 16 МиБ", "Choose a backup smaller than 16 MiB")
      )
      let data = try Backup.open(Data(contentsOf: url), password: key)
      let g = try JSONDecoder().decode(Gateway.self, from: data)
      _ = try g.config()
      return g
    }) { g in
      model.draft = g
      password = ""
      info = tr("Проверьте черновик перед применением", "Review the draft before applying")
    }
  }
}
