import SwiftUI

struct Overview: View {
  @EnvironmentObject var model: Dashboard
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var g: Gateway { model.saved ?? model.draft }
  private var current: String { model.running ? model.active : g.route }
  private var node: Node? { g.nodes.first { $0.tag == current } }
  private var direct: Bool {
    g.regional != nil || g.route == "direct" || g.rules.contains { $0.action == "direct" }
      || g.clients.contains { $0.route == "direct" }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if model.saved == nil { setup }
        route
        if model.saved != nil {
          HStack(spacing: 0) {
            metric(
              tr("Приём", "Download"), "arrow.down",
              bytes(model.running ? model.stats.speed.down : 0) + tr("/с", "/s"))
            Divider()
            metric(
              tr("Передача", "Upload"), "arrow.up",
              bytes(model.running ? model.stats.speed.up : 0) + tr("/с", "/s"))
            Divider()
            metric(tr("За 30 дней", "30 days"), "chart.bar", bytes(model.stats.total.sum))
            Divider()
            metric(
              tr("Включено профилей", "Enabled profiles"), "person.2",
              String(g.clients.filter(\.enabled).count))
          }.padding(.vertical, 16).background(DS.raised, in: RoundedRectangle(cornerRadius: 16))
          HStack(alignment: .top, spacing: 16) {
            Panel(tr("Прямой выход", "Direct access"), "shield") {
              Label(
                direct
                  ? tr("Разрешён по правилам", "Allowed by policy") : tr("Запрещён", "Blocked"),
                systemImage: direct ? "info.circle" : "checkmark.shield"
              )
              .foregroundStyle(direct ? DS.warning : DS.ok)
              if let policy = g.regional {
                Text(tr("Сервисы РФ", "RU sites") + " · " + policy.list.title + " → Mac")
                  .foregroundStyle(DS.muted)
              }
              link(tr("Настроить маршруты", "Edit routes"), .routes)
            }
            Panel(tr("Состояние сети", "Network status"), "waveform.path.ecg") {
              LabeledContent(
                tr("Задержка TCP", "TCP latency"),
                value: model.latency.map { String($0) + tr(" мс", " ms") } ?? "—")
              LabeledContent(
                tr("Внешний IP профиля", "Profile exit IP"),
                value: model.exitIP.isEmpty ? "—" : model.exitIP)
              link(tr("Открыть диагностику", "Open diagnostics"), .diagnostics)
            }
          }
          if let last = model.logs.last {
            Button {
              model.page = .logs
            } label: {
              HStack {
                Image(systemName: "clock")
                Text(RelayEvent(last).message())
                Spacer()
                Text(Page.logs.title)
                Image(systemName: "chevron.right")
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(DS.muted).padding(.horizontal, 8)
          }
        }
      }
    }
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(tr("Настройте Nest Relay на этом Mac", "Set up Nest Relay on this Mac")).font(
        DS.text(23, .bold))
      Text(
        tr(
          "Устройства подключаются к Mac по одному профилю. Выход в интернет можно менять здесь.",
          "Devices connect to this Mac with a single profile. Change the internet exit here.")
      ).foregroundStyle(DS.muted)
      VStack(spacing: 0) {
        step(
          1, .nodes,
          tr("Укажите адрес Mac и добавьте сервер", "Set the Mac address and add a server"),
          tr("Импорт профиля или установка на VPS", "Import a profile or deploy to a VPS"),
          !g.nodes.isEmpty && g.host != "127.0.0.1")
        Divider()
        step(
          2, .routes, tr("Выберите основной маршрут", "Choose the default route"),
          tr("Через сервер или напрямую с Mac", "Via a server or directly from Mac"),
          g.route != "block" || g.automatic != nil)
        Divider()
        step(
          3, .clients, tr("Добавьте устройство", "Add a device"),
          tr("После запуска будет доступен QR-код", "Get a QR code after starting"),
          !g.clients.isEmpty)
      }
      HStack {
        Text(
          tr(
            "После запуска служба будет включаться при входе в macOS.",
            "Starting Nest Relay enables launch at login.")
        ).foregroundStyle(DS.muted).font(DS.text(12))
        Spacer()
        link(tr("Проверить сеть", "Check network"), .diagnostics)
      }
    }.padding(22).background(DS.raised, in: RoundedRectangle(cornerRadius: 16))
  }

  private var route: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text(
          model.saved == nil
            ? tr("Предпросмотр маршрута", "Route preview")
            : model.running
              ? tr("Активный маршрут", "Active route") : tr("Основной маршрут", "Default route")
        ).font(DS.heading)
        Spacer()
        if let date = model.started {
          Text(date, style: .timer).font(DS.mono).foregroundStyle(DS.muted)
        }
        link(tr("Схема", "Route map"), .routes)
      }
      HStack(spacing: 12) {
        station(
          "laptopcomputer.and.iphone", Page.clients.title,
          tr("Профилей", "Profiles") + " · " + String(g.clients.filter(\.enabled).count), .clients)
        connection(0)
        station(
          "desktopcomputer", g.name, "VLESS · " + g.transport.uppercased() + " · " + String(g.port),
          .nodes)
        connection(1)
        station(
          node != nil ? "server.rack" : current == "direct" ? "globe" : "lock",
          (node?.deployment == nil ? node?.name : node?.host)
            ?? (current == "direct"
              ? tr("Напрямую", "Direct")
              : current == "block" ? tr("Выход закрыт", "Blocked") : tr("Нет данных", "Unknown")),
          node?.protocolName
            ?? (current == "direct"
              ? tr("С этого Mac", "Via this Mac") : tr("Проверить маршрут", "Check route")),
          .routes)
      }.padding(.vertical, 6)
      if !model.draft.nodes.isEmpty {
        Divider()
        ExitMode()
        HStack(spacing: 12) {
          if let group = node?.deployment {
            ForEach(g.nodes.filter { $0.deployment == group }) { candidate in
              if candidate.tag == current && g.automatic == nil {
                Label(candidate.protocolName, systemImage: "checkmark")
                  .font(DS.text(13, .semibold)).padding(.horizontal, 12).frame(minHeight: 30)
                  .foregroundStyle(DS.canvas).background(DS.ink, in: Capsule())
                  .accessibilityAddTraits(.isSelected)
              } else {
                Button(candidate.protocolName) { model.selectExit(candidate) }
                  .buttonStyle(DSButtonStyle()).disabled(!model.running || model.dirty)
              }
            }
          }
        }
        if !model.running || model.dirty {
          Text(
            model.dirty
              ? tr(
                "Выбор сохранён в черновике. Нажмите «Применить» или «Запустить».",
                "Selection is in the draft. Apply or start Nest Relay.")
              : tr(
                "Быстрое переключение доступно после запуска.", "Start Nest Relay to switch exits.")
          ).font(DS.caption).foregroundStyle(DS.muted)
        }
      }
    }.padding(20).background(DS.raised, in: RoundedRectangle(cornerRadius: 16))
  }

  private var activeRoute: String? {
    guard model.running, current == "direct" || node != nil else { return nil }
    return current
  }

  private func connection(_ leg: CGFloat) -> some View {
    let connected = activeRoute != nil
    return HStack(spacing: -2) {
      Rectangle().fill(activeRoute != nil ? DS.ok : DS.muted.opacity(0.45)).frame(
        height: 1)
      Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(
        DS.muted)
    }.frame(maxWidth: 115)
      .overlay {
        if !reduceMotion {
          GeometryReader { bounds in
            Circle().fill(DS.brand).frame(width: 8, height: 8)
              .keyframeAnimator(initialValue: CGFloat.zero, trigger: activeRoute) { dot, phase in
                let progress = phase - leg
                dot.position(
                  x: 4 + max(0, bounds.size.width - 8) * progress,
                  y: bounds.size.height / 2
                )
                .opacity(connected && progress > 0 && progress < 1 ? 1 : 0)
              } keyframes: { _ in
                MoveKeyframe(CGFloat.zero)
                LinearKeyframe(CGFloat(2), duration: 0.9)
              }
          }.allowsHitTesting(false)
        }
      }
      .overlay(alignment: .bottom) {
        if activeRoute != nil {
          Text(bytes(model.stats.speed.down + model.stats.speed.up) + tr("/с", "/s"))
            .font(DS.caption).foregroundStyle(DS.ok).lineLimit(1).minimumScaleFactor(0.7).offset(
              y: -14)
        }
      }.accessibilityHidden(true)
  }
  private func station(_ icon: String, _ title: String, _ detail: String, _ page: Page) -> some View
  {
    Button {
      model.page = page
    } label: {
      VStack(spacing: 7) {
        Image(systemName: icon).font(.system(size: 24, weight: .light)).frame(height: 32)
        Text(title).font(DS.text(14, .bold)).lineLimit(1).truncationMode(.middle)
        Text(detail).font(DS.text(12, .medium)).lineLimit(1).foregroundStyle(DS.muted)
      }.frame(minWidth: 150, maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain).help(title + " · " + page.title)
  }
  private func link(_ text: String, _ page: Page) -> some View {
    Button {
      model.page = page
    } label: {
      HStack(spacing: 4) {
        Text(text)
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
      }.font(DS.text(12, .semibold)).frame(minHeight: 24).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private func metric(_ title: String, _ icon: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: icon).font(DS.text(12)).foregroundStyle(DS.muted)
      Text(value).font(DS.number(18, .medium)).lineLimit(1).minimumScaleFactor(0.76)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18)
  }
  private func step(_ n: Int, _ page: Page, _ text: String, _ detail: String, _ done: Bool)
    -> some View
  {
    Button {
      model.page = page
    } label: {
      HStack(spacing: 12) {
        Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle").font(.system(size: 19))
          .foregroundStyle(done ? DS.ok : DS.ink)
        Text(text).font(DS.text(13, .semibold))
        Spacer()
        Text(detail).foregroundStyle(DS.muted).font(DS.text(12))
        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(DS.muted)
      }.frame(minHeight: 45).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

struct EventsView: View {
  @EnvironmentObject var model: Dashboard
  @State private var query = ""
  var body: some View {
    let events = model.logs.reversed().map(RelayEvent.init).filter {
      query.isEmpty || $0.message().localizedCaseInsensitiveContains(query)
    }
    VStack(spacing: 12) {
      HStack {
        TextField(tr("Найти событие", "Search events"), text: $query).textFieldStyle(.roundedBorder)
          .frame(maxWidth: 300)
        Spacer()
        Text(tr("События", "Events") + " · " + String(events.count)).foregroundStyle(DS.muted)
      }
      if events.isEmpty {
        ContentUnavailableView(
          query.isEmpty
            ? tr("Событий пока нет", "No events yet")
            : tr("Ничего не найдено", "No matching events"), systemImage: "list.bullet.rectangle")
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(events.indices, id: \.self) { i in
              let entry = events[i]
              HStack(spacing: 12) {
                Image(systemName: entry.warning ? "exclamationmark.triangle" : "info.circle")
                  .foregroundStyle(entry.warning ? DS.warning : DS.muted)
                if let date = entry.date {
                  Text(date, format: .dateTime.day().month().hour().minute().second()).font(DS.mono)
                    .foregroundStyle(DS.muted)
                }
                Text(entry.message()).textSelection(.enabled)
                Spacer()
              }.padding(13)
              if i != events.indices.last { Divider() }
            }
          }.background(DS.raised, in: RoundedRectangle(cornerRadius: 12))
        }
      }
    }
  }
}
struct DiagnosticsView: View {
  @EnvironmentObject var model: Dashboard
  @State private var selected: UUID?
  var profiles: [Client] { model.saved?.clients.filter(\.enabled) ?? [] }
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Panel(tr("Сеть Mac", "Mac network"), "network") {
          HStack {
            Button(tr("Проверить сеть", "Check network")) { model.diagnose(false) }.buttonStyle(
              DSButtonStyle(primary: true))
            Button(tr("Проверить с внешним IP", "Include public IP")) {
              model.diagnose(true)
            }.buttonStyle(DSButtonStyle())
            if model.checking { ProgressView().controlSize(.small) }
          }.disabled(model.checking)
          Text(
            tr(
              "Внешняя проверка отправляет запрос в ipify и подключается с Mac к адресу для клиентов по TCP.",
              "The external check contacts ipify and tests the client address over TCP from this Mac."
            )
          ).font(DS.caption).foregroundStyle(DS.muted)
          VStack(alignment: .leading, spacing: 8) {
            ForEach(model.report.indices, id: \.self) { i in
              if i > 0 { Divider() }
              let row = model.report[i]
              if let separator = row.range(of: " · ") {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                  Text(String(row[..<separator.lowerBound])).font(DS.mono).foregroundStyle(DS.muted)
                    .frame(width: 154, alignment: .leading)
                  Text(String(row[separator.upperBound...]))
                }
              } else {
                Text(row).foregroundStyle(DS.muted)
              }
            }
          }.textSelection(.enabled)
        }
        Panel(
          tr("Внешний IP устройства", "Device exit IP"),
          "point.topleft.down.to.point.bottomright.curvepath"
        ) {
          Picker(tr("Профиль", "Profile"), selection: $selected) {
            Text("—").tag(nil as UUID?)
            ForEach(profiles) { c in Text(c.name).tag(Optional(c.id)) }
          }
          Button(tr("Узнать IP выхода через ipify", "Get exit IP via ipify")) {
            if let g = model.saved, let c = profiles.first(where: { $0.id == selected }) {
              model.exitIP = ""
              model.perform({ try ExitCheck.address(gateway: g, client: c, engine: Control.engine) }
              ) { model.exitIP = c.name + " · " + $0 }
            }
          }.buttonStyle(DSButtonStyle()).disabled(
            !model.running || !profiles.contains(where: { $0.id == selected }))
          if !model.running {
            Text(tr("Для проверки запустите Nest Relay.", "Start Nest Relay to run this check."))
              .foregroundStyle(DS.muted)
          }
          if !model.exitIP.isEmpty { Text(model.exitIP).font(DS.mono).textSelection(.enabled) }
          Text(
            tr(
              "Проверяется применённый профиль на этом Mac. Вход извне проверяйте через мобильную сеть.",
              "Tests the applied profile on this Mac. Test internet ingress separately over cellular."
            )
          ).font(DS.caption).foregroundStyle(DS.muted)
        }
      }
    }.onAppear {
      selected = profiles.first?.id
      if model.report.isEmpty { model.diagnose(false) }
    }
  }
}
