import SwiftUI
import UniformTypeIdentifiers

struct Nodes: View {
  @EnvironmentObject var model: Dashboard
  @State private var input = ""
  @State private var editing: Node?
  @State private var results = [UUID: String]()
  @State private var pending: Node?
  @State private var managed: Node?
  @State private var deploying = false
  @State private var recoveryIDs: Set<UUID>?
  private var hasRecovery: Bool { recoveryIDs != nil }
  private func refreshRecovery() {
    recoveryIDs =
      FileManager.default.fileExists(atPath: VPSRequest.recovery.path)
      ? Set((try? VPSRequest.recover().map(\.id)) ?? []) : nil
  }
  @State private var copied: UUID?
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        localServer
        remoteServers
      }
    }
    .onChange(of: model.saved, initial: true) { refreshRecovery() }
    .sheet(
      isPresented: $deploying,
      onDismiss: {
        refreshRecovery()
      }
    ) { DeployView(onAdd: deployed) }
    .sheet(item: $managed) { node in DeployView(onAdd: deployed, managed: node) }
    .sheet(item: $editing) { node in
      NodeForm(node: node) { n in
        if let i = model.draft.nodes.firstIndex(where: { $0.id == n.id }) {
          model.draft.nodes[i] = n
          results[n.id] = nil
        } else {
          add([n])
        }
      }
    }
    .confirmationDialog(
      tr("Удалить сервер из черновика?", "Remove server from draft?"),
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    ) {
      Button(tr("Удалить", "Remove"), role: .destructive) {
        guard let n = pending else { return }
        model.draft.nodes.removeAll { $0.id == n.id }
        if model.draft.autoCandidates.isEmpty { model.draft.automatic = nil }
        model.draft.backups.removeAll { $0 == n.tag }
        if model.draft.route == n.tag {
          model.draft.route = "block"
          model.draft.backups = []
        }
        for i in model.draft.clients.indices where model.draft.clients[i].route == n.tag {
          model.draft.clients[i].route = "block"
        }
        for i in model.draft.rules.indices where model.draft.rules[i].action == n.tag {
          model.draft.rules[i].action = "block"
        }
      }
    } message: {
      Text(
        tr("Связанные маршруты будут заблокированы.", "Routes using this server will be blocked."))
    }
  }
  private var localServer: some View {
    Panel(tr("Сервер на этом Mac", "Server on this Mac"), "desktopcomputer") {
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
        GridRow {
          Text(tr("Название", "Name"))
          TextField("Nest Relay", text: $model.draft.name)
            .accessibilityLabel(tr("Название сервера", "Server name"))
          Text(tr("Транспорт", "Transport"))
          Picker(tr("Транспорт VLESS", "VLESS transport"), selection: $model.draft.transport) {
            Text("TCP · Vision").tag("tcp")
            Text("XHTTP").tag("xhttp")
          }.labelsHidden()
        }
        GridRow {
          Text(tr("Адрес для клиентов", "Client address"))
          TextField("IP / DDNS", text: $model.draft.host)
            .accessibilityLabel(tr("Адрес для клиентов", "Client address"))
          Text(tr("Входящий порт", "Inbound port"))
          TextField(
            tr("Входящий порт", "Inbound port"), value: $model.draft.port,
            format: .number.grouping(.never)
          )
          .font(DS.mono)
        }
        GridRow {
          Text(tr("Сайт REALITY", "REALITY site"))
          TextField("SNI", text: $model.draft.sni)
          Text(tr("Порт сайта", "Site port"))
          TextField(
            tr("Порт сайта", "Site port"), value: $model.draft.targetPort,
            format: .number.grouping(.never)
          )
          .font(DS.mono)
        }
        GridRow {
          Text(tr("Принимать на", "Listen on"))
          Picker(tr("Адрес привязки", "Bind address"), selection: $model.draft.listen) {
            Text("IPv4 · 0.0.0.0").tag("0.0.0.0")
            Text("IPv6 · ::").tag("::")
            Text("Mac · 127.0.0.1").tag("127.0.0.1")
          }.labelsHidden()
          if model.draft.transport == "xhttp" {
            Text(tr("Путь XHTTP", "XHTTP path"))
            TextField(tr("Путь XHTTP", "XHTTP path"), text: $model.draft.path)
          } else {
            Text(tr("Защита", "Security"))
            Text("X25519 · REALITY").font(DS.caption).foregroundStyle(DS.muted)
          }
        }
      }.textFieldStyle(.roundedBorder)
      Text(
        tr(
          "Укажите IP или домен Mac и доступный сайт с TLS 1.3 для REALITY. Для доступа из интернета перенаправьте входящий TCP-порт на Mac в настройках роутера.",
          "Enter this Mac’s IP or domain and a reachable TLS 1.3 site for REALITY. Forward the inbound TCP port to this Mac on your router for internet access."
        )
      ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      if model.draft.host == "127.0.0.1" || model.draft.listen == "127.0.0.1" {
        Label(
          tr(
            "С адресом 127.0.0.1 подключиться можно только с этого Mac.",
            "With 127.0.0.1, only this Mac can connect."),
          systemImage: "exclamationmark.triangle"
        ).font(DS.caption).foregroundStyle(DS.warning)
      }
    }
  }

  private var remoteServers: some View {
    Panel(tr("Удалённые серверы", "Remote servers"), "server.rack") {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          if model.draft.nodes.isEmpty {
            Text(tr("Удалённых серверов пока нет", "No remote servers yet")).fontWeight(.semibold)
          }
          Text("VLESS · Hysteria 2 · AmneziaWG 3.1").font(DS.caption).foregroundStyle(DS.muted)
        }
        Spacer()
        Button {
          deploying = true
        } label: {
          Label(tr("Развернуть на VPS", "Deploy to VPS"), systemImage: "plus")
        }.buttonStyle(DSButtonStyle(primary: true)).disabled(hasRecovery)
      }
      if let ids = recoveryIDs, !ids.isEmpty, ids.isSubset(of: Set(model.draft.nodes.map(\.id))) {
        Label(
          tr("Примените черновик, чтобы сохранить профили.", "Apply the draft to save profiles."),
          systemImage: "lock.doc"
        ).foregroundStyle(DS.warning)
      } else if hasRecovery {
        Button(tr("Восстановить профили", "Recover profiles")) {
          do { deployed(try VPSRequest.recover()) } catch {
            model.issue = displayError(error)
          }
        }.buttonStyle(DSButtonStyle(primary: false))
      }
      if !model.draft.nodes.isEmpty {
        ExitMode()
        Text(
          tr(
            "Выбор сервера меняет основной маршрут. Если служба работает и нет правок, маршрут изменится сразу. TCP-соединения могут прерваться.",
            "Select a server to change the default route. If Nest Relay is running without draft edits, it switches immediately. TCP sessions may disconnect."
          )
        ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      }
      ForEach(model.draft.nodes) { node in
        Divider()
        if let group = node.deployment,
          model.draft.nodes.first(where: { $0.deployment == group })?.id == node.id
        {
          Button {
            managed = node
          } label: {
            Label(tr("Управление VPS · ", "Manage VPS · ") + node.host, systemImage: "gearshape")
          }.buttonStyle(DSButtonStyle())
        }
        serverRow(node)
      }
      Divider()
      importControls
    }
  }

  private func serverRow(_ node: Node) -> some View {
    let selected = model.draft.route == node.tag
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(node.name).fontWeight(.semibold).lineLimit(1).help(node.name)
        Text(
          "\(node.host):\(String(node.port)) · \(node.isUDP ? "UDP" : "TCP") · \(node.protocolName)"
        )
        .font(DS.mono).foregroundStyle(DS.muted).lineLimit(1).truncationMode(.middle)
        if model.running && !model.dirty, let summary = model.health?.summary(node.tag) {
          Text((model.active == node.tag ? tr("Активен · ", "Active · ") : "") + summary).font(
            DS.caption)
        } else if node.verifiedAtInstall == false {
          Label(
            tr("Нет ответа при установке", "No response at installation"),
            systemImage: "exclamationmark.triangle"
          )
          .font(DS.caption).foregroundStyle(DS.warning)
        }
        if let result = results[node.id] {
          Text(result).font(DS.mono).textSelection(.enabled)
        }
      }
      Spacer(minLength: 0)
      if selected {
        Label(tr("Основной", "Default"), systemImage: "checkmark.circle.fill")
          .font(DS.caption).foregroundStyle(DS.ok)
      } else {
        Button(tr("Выбрать", "Select")) {
          if model.running && !model.dirty {
            model.selectExit(node)
          } else {
            model.draft.connect(node.tag, client: nil)
          }
        }.buttonStyle(DSButtonStyle(primary: false))
      }
      serverActions(node)
    }
  }

  @ViewBuilder private func serverActions(_ node: Node) -> some View {
    Button(tr("IP через ipify", "IP via ipify")) {
      results[node.id] = "…"
      model.perform({
        (try? ExitCheck.probe(node, engine: Control.engine))
          ?? tr("Нет ответа", "No reply")
      }) { results[node.id] = $0 }
    }.buttonStyle(DSButtonStyle(primary: false)).help(
      tr(
        "HTTPS через этот узел. ipify увидит IP выхода.",
        "HTTPS through this node. ipify sees your exit address.")
    )
    .disabled(
      node.amnezia != nil && model.running
        && (model.saved?.autoCandidates.contains(node) == true || model.active == node.tag
          || model.saved?.rules.contains { $0.action == node.tag } == true
          || model.saved?.clients.contains { $0.route == node.tag } == true)
    )
    if node.isUDP || node.deployment != nil {
      Button {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(node.link(), forType: .string)
        pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        copied = node.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = nil }
      } label: {
        Label(
          tr("Скопировать секретный профиль VPS", "Copy secret VPS profile"),
          systemImage: copied == node.id ? "checkmark" : "doc.on.doc"
        )
        .labelStyle(.iconOnly).frame(width: 28, height: 28)
      }.buttonStyle(.plain).help(tr("Скопировать секретный профиль VPS", "Copy secret VPS profile"))
    } else {
      Button(tr("Проверить TCP", "Test TCP")) {
        results[node.id] = "…"
        Task {
          let ms = await Diagnostics.latency(host: node.host, port: node.port)
          results[node.id] = ms.map { "\($0) " + tr("мс", "ms") } ?? tr("Нет ответа", "No reply")
        }
      }.buttonStyle(DSButtonStyle(primary: false))
      Button {
        editing = node
      } label: {
        Label(tr("Изменить сервер", "Edit server"), systemImage: "pencil")
          .labelStyle(.iconOnly).frame(width: 28, height: 28)
      }.buttonStyle(.plain).help(tr("Изменить сервер", "Edit server"))
    }
    Button {
      pending = node
    } label: {
      Label(tr("Удалить сервер", "Remove server"), systemImage: "trash")
        .labelStyle(.iconOnly).frame(width: 28, height: 28)
    }.buttonStyle(.plain).foregroundStyle(DS.fault).help(tr("Удалить сервер", "Remove server"))
  }

  @ViewBuilder private var importControls: some View {
    TextField(
      tr("Вставьте ссылки VLESS, Hysteria 2 или JSON", "Paste VLESS or Hysteria 2 links, or JSON"),
      text: $input, axis: .vertical
    ).textFieldStyle(.roundedBorder).lineLimit(2...5).privacySensitive()
    HStack(spacing: 8) {
      Button(tr("Импортировать", "Import")) {
        do { add(try NodeImport.parse(input)) } catch {
          model.issue = displayError(error)
        }
      }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button(tr("QR-код из файла", "QR image")) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let file = panel.url {
          model.perform({ try NodeImport.qr(file) }, done: add)
        }
      }
      Button(tr("Вручную", "Manual")) { editing = Node() }
      Spacer()
      Button(Page.routes.title) { model.page = .routes }
    }.buttonStyle(DSButtonStyle(primary: false))
  }

  private func deployed(_ nodes: [Node]) {
    let found = Set(model.draft.nodes.map(\.id))
    let additions = nodes.filter { !found.contains($0.id) }
    if model.draft.nodes.isEmpty && model.saved == nil && model.draft.route == "block" {
      model.draft.route = nodes.first { $0.verifiedAtInstall == true }?.tag ?? "block"
    }
    model.draft.nodes += additions
    refreshRecovery()
  }

  func add(_ nodes: [Node]) {
    if model.draft.nodes.isEmpty && model.saved == nil && model.draft.route == "block",
      let first = nodes.first
    {
      model.draft.route = first.tag
    }
    model.draft.nodes += nodes
    input = ""
  }
}

struct NodeForm: View {
  @Environment(\.dismiss) var dismiss
  @State var node: Node
  var save: (Node) -> Void
  @State private var error = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(tr("Сервер VLESS", "VLESS server"), systemImage: "server.rack").font(DS.heading)
      Form {
        TextField(tr("Название", "Name"), text: $node.name)
        TextField(tr("Адрес", "Address"), text: $node.host)
        TextField(tr("Порт", "Port"), value: $node.port, format: .number.grouping(.never))
        TextField("UUID", text: $uuid)
        Picker(tr("Защита", "Security"), selection: $node.security) {
          Text("REALITY").tag("reality")
          Text("TLS").tag("tls")
        }
        TextField("SNI", text: $node.sni)
        TextField(tr("Отпечаток браузера", "Fingerprint"), text: $node.fp)
        if node.security == "reality" {
          TextField(tr("Открытый ключ", "Public key"), text: $node.key)
          TextField(tr("Короткий ID", "Short ID"), text: $node.sid)
          TextField("SpiderX", text: $node.spider)
        } else {
          TextField("ALPN", text: $node.alpn)
        }
        Picker(tr("Транспорт", "Transport"), selection: $node.transport) {
          Text("TCP").tag("tcp")
          Text("XHTTP").tag("xhttp")
        }
        if node.transport == "tcp" {
          Picker(tr("Поток", "Flow"), selection: $node.flow) {
            Text("—").tag("")
            Text("Vision").tag("xtls-rprx-vision")
          }
        } else {
          TextField(tr("Путь", "Path"), text: $node.path)
          TextField(tr("Заголовок Host", "Host"), text: $node.httpHost)
          Picker(tr("Режим", "Mode"), selection: $node.mode) {
            ForEach(["auto", "packet-up", "stream-up", "stream-one"], id: \.self) { Text($0) }
          }
        }
      }.formStyle(.grouped).scrollContentBackground(.hidden).onAppear {
        uuid = node.host.isEmpty ? "" : node.user.uuidString
      }
      if !error.isEmpty {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DS.fault)
      }
      HStack {
        Button(tr("Отмена", "Cancel")) { dismiss() }.buttonStyle(DSButtonStyle(primary: false))
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button(tr("Сохранить", "Save")) {
          guard let id = UUID(uuidString: uuid) else {
            error = tr("Укажите корректный UUID.", "Enter a valid UUID.")
            return
          }
          node.user = id
          if node.name.isEmpty { node.name = node.host }
          if node.security == "tls" {
            node.sid = ""
            node.key = ""
            node.spider = ""
          } else {
            node.alpn = ""
          }
          if node.transport == "tcp" {
            node.path = "/"
            node.httpHost = ""
            node.mode = "auto"
          } else {
            node.flow = ""
          }
          do {
            try node.validate()
            save(node)
            dismiss()
          } catch { self.error = displayError(error) }
        }.buttonStyle(DSButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 540, height: 590).dsSheet()
  }
  @State private var uuid = ""
}
