import SwiftUI
import UniformTypeIdentifiers

private let routeProtocols = ["http", "tls", "quic", "bittorrent"]

private struct ClientPicker: View {
  let gateway: Gateway
  @Binding var client: UUID?
  let empty: String
  var body: some View {
    Picker(tr("Клиент", "Client"), selection: $client) {
      Text(empty).tag(nil as UUID?)
      ForEach(gateway.clients) { c in Text(c.name).tag(Optional(c.id)) }
    }.lineLimit(1).frame(maxWidth: .infinity)
  }
}

private struct DestinationPicker: View {
  let gateway: Gateway
  @Binding var tag: String
  var inherit = false
  var body: some View {
    Picker(tr("Выход", "Exit"), selection: $tag) {
      if inherit { Text(gateway.title("")).tag("") }
      ForEach(gateway.nodes) { n in Text(n.name).tag(n.tag) }
      Text(gateway.title("block")).tag("block")
      Text(gateway.title("direct")).tag("direct")
    }.lineLimit(1).frame(maxWidth: .infinity)
  }
}

private struct RuleForm: View {
  let gateway: Gateway
  @State var rule: Rule
  let save: (Rule) -> Void
  @Environment(\.dismiss) private var dismiss
  private var valid: Bool { (try? rule.json(clients: gateway.clients)) != nil }
  private var example: String {
    switch rule.field {
    case "domain": return "example.org"
    case "ip": return "192.0.2.0/24"
    case "geoip": return "de"
    case "geosite": return "github"
    default: return "443"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(tr("Правило маршрутизации", "Routing rule")).font(DS.heading)
      Form {
        ClientPicker(
          gateway: gateway, client: $rule.client, empty: tr("Все клиенты", "All clients"))
        Picker(tr("Условие", "Match"), selection: $rule.field) {
          ForEach(["domain", "ip", "geoip", "geosite", "port", "protocol"], id: \.self) {
            Text(ruleKind($0)).tag($0)
          }
        }.onChange(of: rule.field) { _, value in rule.value = value == "protocol" ? "tls" : "" }
        if rule.field == "protocol" {
          Picker(tr("Значение", "Value"), selection: $rule.value) {
            ForEach(routeProtocols, id: \.self) { Text($0.uppercased()).tag($0) }
          }
        } else {
          TextField(tr("Значение", "Value"), text: $rule.value, prompt: Text(example))
        }
        DestinationPicker(gateway: gateway, tag: $rule.action)
      }
      if !rule.value.isEmpty && !valid {
        Text(tr("Проверьте значение условия", "Check the match value")).foregroundStyle(DS.fault)
      }
      HStack {
        Spacer()
        Button(tr("Отмена", "Cancel")) { dismiss() }
          .buttonStyle(DSButtonStyle(primary: false)).keyboardShortcut(.cancelAction)
        Button(tr("Сохранить", "Save")) {
          save(rule)
          dismiss()
        }
        .buttonStyle(DSButtonStyle(primary: true)).keyboardShortcut(.defaultAction).disabled(!valid)
      }
    }.padding(24).frame(width: 470).dsSheet()
  }
}

struct RoutesView: View {
  @EnvironmentObject var model: Dashboard
  @Binding var gateway: Gateway
  @State private var client: UUID?
  @State private var page = 0
  @State private var editing: Rule?
  @State private var zoom: CGFloat = 1
  @State private var offsets: [String: CGSize] = [:]
  @State private var history: [Gateway] = []
  @State private var future: [Gateway] = []
  @State private var expected: Gateway?
  @State private var errorText = ""

  private var current: Client? { gateway.clients.first { $0.id == client } }
  private var mainRoute: String {
    gateway.automatic != nil && model.running && !model.dirty ? model.active : gateway.route
  }
  private var destination: String { current?.route ?? mainRoute }
  private var effective: String { destination.isEmpty ? mainRoute : destination }

  // Changes stay in the parent draft. An external edit invalidates the stack.
  private func change(_ edit: (inout Gateway) -> Void) {
    var next = gateway
    edit(&next)
    guard next != gateway else { return }
    history = Array(history.suffix(39)) + [gateway]
    future = []
    expected = next
    gateway = next
  }

  private func connect(_ tag: String) {
    change { $0.connect(tag, client: client) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 8) {
        Picker(tr("Раздел маршрутов", "Route section"), selection: $page) {
          Text(tr("Схема", "Map")).tag(0)
          Text(tr("Правила", "Rules") + " · \(gateway.rules.count)").tag(1)
          Text(tr("Сервисы РФ", "RU sites")).tag(3)
          Text(tr("Проверка", "Preview")).tag(2)
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 465, alignment: .leading)
        Spacer()
        Menu {
          Button(tr("Сохранить шаблон…", "Save template…")) {
            transfer(importing: false, template: true)
          }
          Button(tr("Загрузить в черновик…", "Load into draft…")) {
            transfer(importing: true, template: true)
          }
        } label: {
          Label(tr("Шаблоны", "Templates"), systemImage: "doc.on.doc")
        }
        .fixedSize().help(tr("Шаблоны маршрутов", "Route templates"))
        Button {
          guard let previous = history.popLast() else { return }
          future.append(gateway)
          expected = previous
          gateway = previous
        } label: {
          Label(tr("Отменить", "Undo"), systemImage: "arrow.uturn.backward").labelStyle(.iconOnly)
        }
        .disabled(history.isEmpty || expected != gateway).help(tr("Отменить", "Undo"))
        Button {
          guard let next = future.popLast() else { return }
          history.append(gateway)
          expected = next
          gateway = next
        } label: {
          Label(tr("Повторить", "Redo"), systemImage: "arrow.uturn.forward").labelStyle(.iconOnly)
        }
        .disabled(future.isEmpty || expected != gateway).help(tr("Повторить", "Redo"))
      }
      GeometryReader { _ in
        switch page {
        case 0: map
        case 1: rules
        case 3: RegionalView(gateway: gateway) { policy in change { $0.regional = policy } }
        default: RouteTest(gateway: gateway, client: $client)
        }
      }
      .clipped()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onChange(of: gateway) { _, value in
      if expected != value {
        history = []
        future = []
        expected = nil
      }
      if current == nil { client = nil }
    }
    .sheet(item: $editing) { item in
      RuleForm(gateway: gateway, rule: item) { saved in
        change { g in
          if let i = g.rules.firstIndex(where: { $0.id == saved.id }) {
            g.rules[i] = saved
          } else {
            g.rules.append(saved)
          }
        }
      }
    }
    .alert(
      tr("Маршруты", "Routes"),
      isPresented: Binding(get: { !errorText.isEmpty }, set: { _ in errorText = "" })
    ) {
      Button(tr("Понятно", "OK")) {}
    } message: {
      Text(errorText)
    }
  }

  private var map: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 16) {
        ClientPicker(
          gateway: gateway, client: $client, empty: tr("Основной маршрут", "Default route"))
        DestinationPicker(
          gateway: gateway, tag: Binding(get: { destination }, set: connect), inherit: client != nil
        )
      }
      HStack {
        Text(
          gateway.automatic != nil && client == nil
            ? tr(
              "Авто · выбор выхода вручную отключит авторежим.",
              "Auto · selecting an exit turns off auto mode.")
            : tr(
              "Выберите выход на схеме. Блоки можно перетаскивать.",
              "Select an exit to connect. Drag blocks to arrange.")
        )
        .font(DS.caption).foregroundStyle(DS.muted)
        Spacer()
        Button {
          zoom = max(0.7, zoom - 0.1)
        } label: {
          Label(tr("Уменьшить", "Zoom out"), systemImage: "minus.magnifyingglass")
            .labelStyle(.iconOnly)
        }.disabled(zoom <= 0.7)
        Button("\(Int((zoom * 100).rounded()))%") {
          zoom = 1
          offsets = [:]
        }
        .font(DS.mono).help(tr("Сбросить расположение", "Reset layout"))
        Button {
          zoom = min(1.5, zoom + 0.1)
        } label: {
          Label(tr("Увеличить", "Zoom in"), systemImage: "plus.magnifyingglass")
            .labelStyle(.iconOnly)
        }.disabled(zoom >= 1.5)
      }.controlSize(.small)
      RouteGraph(
        gateway: gateway, current: current, effective: effective, zoom: zoom,
        offsets: $offsets, connect: connect, openRules: { page = 1 }
      )
      .frame(minHeight: 120)
      if effective == "direct" {
        Label(
          tr("Прямой выход использует IP этого Mac", "Direct traffic uses this Mac’s IP"),
          systemImage: "exclamationmark.triangle"
        ).foregroundStyle(DS.warning)
      }
      if client == nil && gateway.nodes.contains(where: { $0.tag == gateway.route && !$0.isUDP }) {
        backups
      }
    }
  }

  private var backups: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(tr("Резервирование", "Failover")).font(DS.body.weight(.semibold))
        Spacer()
        Text(tr("Проверка TCP каждые", "TCP probe every")).font(DS.caption).foregroundStyle(
          DS.muted)
        Stepper(
          "\(gateway.interval) " + tr("с", "s"),
          value: Binding(
            get: { gateway.interval }, set: { value in change { $0.interval = value } }
          ), in: 5...3600, step: 5
        ).fixedSize().help(tr("Интервал проверки TCP", "TCP probe interval"))
        Menu(tr("Добавить", "Add")) {
          ForEach(
            gateway.nodes.filter {
              !$0.isUDP && $0.tag != gateway.route && !gateway.backups.contains($0.tag)
            }
          ) { n in
            Button(n.name) { change { $0.backups.append(n.tag) } }
          }
        }.fixedSize().disabled(
          gateway.nodes.filter { !$0.isUDP }.count <= gateway.backups.count + 1)
      }
      if gateway.backups.isEmpty {
        Text(
          tr(
            "Если основной сервер недоступен, трафик блокируется.",
            "If the primary node is unavailable, traffic is blocked.")
        )
        .font(DS.caption).foregroundStyle(DS.muted)
      } else {
        ScrollView {
          ForEach(Array(gateway.backups.enumerated()), id: \.element) { index, tag in
            HStack {
              Text("\(index + 1).  " + gateway.title(tag)).lineLimit(1)
              Spacer()
              order(index, count: gateway.backups.count) { other in
                change { $0.backups.swapAt(index, other) }
              } remove: {
                change { $0.backups.removeAll { $0 == tag } }
              }
            }
          }
        }.frame(height: CGFloat(min(gateway.backups.count, 3)) * 28)
      }
    }.padding(12)
      .background(DS.surface, in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DS.line))
  }

  private func order(
    _ index: Int, count: Int, move: @escaping (Int) -> Void, remove: @escaping () -> Void
  ) -> some View {
    HStack {
      Button {
        move(index - 1)
      } label: {
        Label(tr("Выше", "Move up"), systemImage: "chevron.up")
      }
      .disabled(index == 0).help(tr("Выше", "Move up"))
      Button {
        move(index + 1)
      } label: {
        Label(tr("Ниже", "Move down"), systemImage: "chevron.down")
      }
      .disabled(index + 1 == count).help(tr("Ниже", "Move down"))
      Button(role: .destructive, action: remove) {
        Label(tr("Удалить", "Delete"), systemImage: "trash")
      }.help(tr("Удалить", "Delete"))
    }.controlSize(.small).labelStyle(.iconOnly)
  }

  private var rules: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(
          tr(
            "Первое подходящее правило важнее маршрута клиента.",
            "First match wins, before the client’s route.")
        )
        .foregroundStyle(DS.muted)
        Spacer()
        Menu {
          Button(tr("Импортировать JSON…", "Import JSON…")) { transfer(importing: true) }
          Button(tr("Сохранить JSON…", "Save JSON…")) { transfer(importing: false) }.disabled(
            gateway.rules.isEmpty)
        } label: {
          Text("JSON")
        }.fixedSize()
        Button {
          editing = Rule()
        } label: {
          Label(tr("Добавить правило", "Add rule"), systemImage: "plus")
        }.buttonStyle(DSButtonStyle(primary: true)).fixedSize()
      }
      if gateway.rules.isEmpty {
        ContentUnavailableView(
          tr("Правил нет", "No rules"), systemImage: "arrow.triangle.branch",
          description: Text(
            tr(
              "Добавьте условие для домена, IP, порта или протокола.",
              "Add a condition for a domain, IP, port or protocol.")))
      } else {
        ScrollView {
          LazyVStack(spacing: 10) {
            ForEach(Array(gateway.rules.enumerated()), id: \.element.id) { index, rule in
              HStack(spacing: 12) {
                Text(String(index + 1)).font(DS.mono).foregroundStyle(DS.muted)
                Button {
                  editing = rule
                } label: {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(rule.value).font(DS.mono)
                    Text(
                      ruleKind(rule.field) + " · "
                        + (gateway.clients.first { $0.id == rule.client }?.name ?? tr("Все", "All"))
                    )
                    .font(DS.caption).foregroundStyle(DS.muted)
                  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Image(systemName: "arrow.right").foregroundStyle(DS.muted)
                Text(gateway.title(rule.action)).frame(maxWidth: 160, alignment: .leading)
                Button {
                  editing = rule
                } label: {
                  Label(tr("Изменить", "Edit"), systemImage: "pencil").labelStyle(.iconOnly)
                }.controlSize(.small)
                order(index, count: gateway.rules.count) { other in
                  change { $0.rules.swapAt(index, other) }
                } remove: {
                  change { $0.rules.removeAll { $0.id == rule.id } }
                }
              }.lineLimit(1)
              Divider()
            }
          }
        }
      }
    }
  }

  private func transfer(importing: Bool, template: Bool = false) {
    let panel: NSSavePanel = importing ? NSOpenPanel() : NSSavePanel()
    panel.allowedContentTypes = [.json]
    if !importing {
      panel.nameFieldStringValue = template ? "Relay-route.json" : "Relay-rules.json"
    }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      if importing {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let data = try input.read(upToCount: 1_048_577) ?? Data()
        if template {
          let updated = try gateway.applyingRouteTemplate(data)
          change { $0 = updated }
        } else {
          let additions = try gateway.importRules(data)
          change { $0.rules.append(contentsOf: additions) }
        }
      } else {
        let data = try template ? gateway.routeTemplate() : JSONEncoder().encode(gateway.rules)
        try data.write(to: url, options: .atomic)
      }
    } catch {
      errorText = tr(
        "Проверьте файл, условия и ссылки на клиентов и узлы.",
        "Check the file, conditions and client or node references.")
    }
  }
}

private struct RouteTest: View {
  let gateway: Gateway
  @Binding var client: UUID?
  @State private var host = ""
  @State private var port = "443"
  @State private var proto = ""

  private var prediction: String {
    if host.isEmpty { return tr("Укажите домен или IP", "Enter a domain or IP") }
    if !port.isEmpty && Int(port) == nil { return tr("Проверьте порт", "Check port") }
    do {
      switch try gateway.preview(host, port: Int(port), proto: proto, client: client) {
      case .regional(let name): return "UnRKN · " + name + " → " + gateway.title("direct")
      case .rule(let index, let tag):
        return tr("Правило", "Rule") + " \(index)  →  " + gateway.title(tag)
      case .unknown(let index):
        return tr("Для правила \(index) не хватает данных", "Rule \(index) needs more information")
      case .client(let tag):
        return tr("Маршрут клиента", "Client route") + "  →  " + gateway.title(tag)
      case .fallback(let tag):
        return gateway.title("") + "  →  " + gateway.title(tag)
      }
    } catch { return displayError(error) }
  }

  var body: some View {
    ScrollView {
      Panel(tr("Проверка маршрута", "Route preview"), "arrow.triangle.branch") {
        Form {
          ClientPicker(gateway: gateway, client: $client, empty: tr("Без привязки", "No binding"))
          TextField(tr("Адрес", "Address"), text: $host, prompt: Text("example.org"))
          TextField(tr("Порт", "Port"), text: $port)
          Picker(tr("Протокол", "Protocol"), selection: $proto) {
            Text(tr("Неизвестен", "Unknown")).tag("")
            ForEach(routeProtocols, id: \.self) { Text($0.uppercased()).tag($0) }
          }
        }
        Divider()
        Text(prediction).font(DS.heading).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(14)
          .background(DS.surface, in: RoundedRectangle(cornerRadius: 12))
        Text(
          tr(
            "Прогноз по черновику учитывает выбранный протокол. Nest Relay не обращается к DNS, GeoIP и GeoSite и не проверяет доступность узлов и клиента.",
            "Draft preview without DNS, GeoIP or GeoSite lookups. Uses the selected protocol. Node availability and client status are not checked."
          )
        )
        .foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

private struct RouteGraph: View {
  let gateway: Gateway
  let current: Client?
  let effective: String
  let zoom: CGFloat
  @Binding var offsets: [String: CGSize]
  let connect: (String) -> Void
  let openRules: () -> Void
  @State private var origin: CGSize?
  private let width: CGFloat = 168
  private let height: CGFloat = 58

  private var tags: [String] { gateway.nodes.map(\.tag) + ["block", "direct"] }
  private var applicable: [Rule] {
    gateway.rules.filter { $0.client == nil || $0.client == current?.id }
  }
  private func backup(_ tag: String) -> Int? {
    guard current?.route.isEmpty != false, let index = gateway.backups.firstIndex(of: tag) else {
      return nil
    }
    return index + 1
  }

  var body: some View {
    GeometryReader { geometry in
      let size = CGSize(
        width: max(570, geometry.size.width),
        height: max(geometry.size.height, CGFloat(tags.count) * 64 + 12))
      ScrollView([.horizontal, .vertical]) {
        content(size)
          .frame(width: size.width, height: size.height)
          .scaleEffect(zoom, anchor: .topLeading)
          .frame(width: size.width * zoom, height: size.height * zoom, alignment: .topLeading)
      }.background(DS.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DS.line))
    }
  }

  private func position(_ key: String, in size: CGSize) -> CGPoint {
    let initial: CGPoint
    if let index = tags.firstIndex(of: key) {
      let gap = min(78, (size.height - 12) / CGFloat(tags.count))
      let y = size.height / 2 + (CGFloat(index) - CGFloat(tags.count - 1) / 2) * gap
      initial = CGPoint(x: size.width - 90, y: y)
    } else {
      initial = CGPoint(x: key == "entry" ? 90 : size.width / 2, y: min(size.height / 2, 146))
    }
    let delta = offsets[key] ?? .zero
    let x = min(max(initial.x + delta.width, width / 2 + 5), size.width - width / 2 - 5)
    let y = min(max(initial.y + delta.height, height / 2 + 5), size.height - height / 2 - 5)
    return CGPoint(x: x, y: y)
  }

  private func content(_ size: CGSize) -> some View {
    ZStack {
      Canvas { context, bounds in
        var dots = Path()
        for x in stride(from: 12.0, to: bounds.width, by: 18.0) {
          for y in stride(from: 12.0, to: bounds.height, by: 18.0) {
            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
          }
        }
        context.fill(dots, with: .color(DS.muted.opacity(0.24)))
        let node = position("rules", in: bounds)
        context.stroke(
          wire(position("entry", in: bounds), node), with: .color(DS.ink), lineWidth: 2.5)
        for tag in tags {
          let primary = tag == effective
          let fallback = backup(tag) != nil
          let conditional = applicable.contains { $0.action == tag }
          guard primary || fallback || conditional else { continue }
          let color = primary ? DS.ink : fallback ? DS.muted : DS.info
          context.stroke(
            wire(node, position(tag, in: bounds)), with: .color(color),
            style: StrokeStyle(
              lineWidth: primary ? 2.5 : 1.8, lineCap: .round, dash: primary ? [] : [5, 5]))
        }
      }
      block(
        "entry", title: current?.name ?? gateway.name, detail: "VLESS · \(gateway.port)",
        icon: current == nil ? "desktopcomputer" : "person.fill", size: size)
      block(
        "rules", title: tr("Правила", "Rules") + " · \(applicable.count)",
        detail: tr("Редактировать", "Edit rules"), icon: "arrow.triangle.branch", size: size)
      ForEach(tags, id: \.self) { tag in
        block(
          tag, title: gateway.title(tag), detail: detail(tag),
          icon: tag == "block" ? "nosign" : tag == "direct" ? "globe" : "server.rack", size: size)
      }
    }
  }

  private func detail(_ tag: String) -> String {
    if tag == effective { return tr("Выбран", "Selected") }
    if let index = backup(tag) { return tr("Резерв", "Backup") + " \(index)" }
    if applicable.contains(where: { $0.action == tag }) { return tr("По правилу", "By rule") }
    return tr("Подключить", "Connect")
  }

  private func wire(_ a: CGPoint, _ b: CGPoint) -> Path {
    var path = Path()
    let direction: CGFloat = b.x >= a.x ? 1 : -1
    let start = CGPoint(x: a.x + direction * width / 2, y: a.y)
    let end = CGPoint(x: b.x - direction * width / 2, y: b.y)
    let middle = (a.x + b.x) / 2
    path.move(to: start)
    path.addCurve(
      to: end, control1: CGPoint(x: middle, y: a.y), control2: CGPoint(x: middle, y: b.y))
    return path
  }

  private func block(_ key: String, title: String, detail: String, icon: String, size: CGSize)
    -> some View
  {
    let selected = key == effective
    let card = RoundedRectangle(cornerRadius: 12)
    return HStack(spacing: 8) {
      Image(systemName: icon).font(.system(size: 15)).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(DS.text(13, .semibold)).minimumScaleFactor(0.82)
        Text(detail).font(DS.caption).foregroundStyle(selected ? DS.canvas : DS.muted)
      }.lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .frame(width: width, height: height)
    .foregroundStyle(selected ? DS.canvas : DS.ink)
    .background(selected ? DS.ink : DS.raised, in: card)
    .overlay(card.strokeBorder(DS.line))
    .contentShape(card)
    .help(title)
    .gesture(
      DragGesture(minimumDistance: 4, coordinateSpace: .global)
        .onChanged { drag in
          let start = origin ?? offsets[key] ?? .zero
          origin = start
          offsets[key] = CGSize(
            width: start.width + drag.translation.width / zoom,
            height: start.height + drag.translation.height / zoom)
        }.onEnded { _ in origin = nil }
    )
    .onTapGesture { activate(key) }
    .accessibilityRepresentation {
      if key == "entry" {
        Text(title + ", " + detail)
      } else {
        Button(title + ", " + detail) { activate(key) }
          .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .position(position(key, in: size))
  }

  private func activate(_ key: String) {
    if key == "rules" { openRules() } else if key != "entry" { connect(key) }
  }
}
