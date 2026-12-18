import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct DeployView: View {
  let onAdd: ([Node]) -> Void
  var managed: Node? = nil
  @State private var action: VPSAction = .restart
  @State private var confirming = false
  @State private var queue = [VPSJob]()
  @State private var results = [(host: String, detail: String, failed: Bool)]()
  @Environment(\.dismiss) private var dismiss
  @State private var host = ""
  @State private var sshPort = "22"
  @State private var user = "root"
  @State private var request = VPSRequest()
  @State private var tcp = "443"
  @State private var hy = "443"
  @State private var awg = "51820"
  @State private var key: SSHServerKey?
  @State private var verified = false
  private enum LoginMethod { case password, file, paste }
  @State private var method: LoginMethod = .password
  @State private var identity: SSHIdentity?
  @FocusState private var pasteFocused: Bool
  @State private var secret = ""
  @State private var sudoPassword = ""
  @State private var info: VPSInfo?
  @State private var progress: String?
  @State private var issue: String?

  private var ready: Bool {
    guard let key else { return false }
    guard key.trusted || verified else { return false }
    switch (method, identity) {
    case (.password, nil): return !secret.isEmpty
    case (.file, .file), (.paste, .pasted): return true
    default: return false
    }
  }

  private var step: Int { info != nil || !results.isEmpty || confirming ? 3 : key != nil ? 2 : 1 }

  private var header: some View {
    let stages = [
      tr("Сервер", "Server"), tr("Доступ", "Access"),
      managed == nil ? tr("Установка", "Installation") : tr("Подтверждение", "Confirm"),
    ]
    return VStack(alignment: .leading, spacing: 12) {
      Label(
        managed == nil
          ? tr("Развернуть на VPS", "Deploy to VPS") : tr("Управление VPS", "Manage VPS"),
        systemImage: "server.rack"
      )
      .font(DS.heading)
      HStack(spacing: 8) {
        ForEach(1...3, id: \.self) { index in
          HStack(spacing: 6) {
            if index < step {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.ok)
            } else {
              Text(String(index)).font(DS.mono)
            }
            Text(stages[index - 1]).fontWeight(index == step ? .semibold : .regular)
          }.foregroundStyle(index == step ? DS.ink : DS.muted)
          if index != 3 { Rectangle().fill(DS.line).frame(height: 1) }
        }
      }.font(DS.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Шаг \(step) из 3", "Step \(step) of 3") + " · " + stages[step - 1])
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      header
      Form {
        if !results.isEmpty {
          report
        } else {
          queued
          if let key {
            if let info {
              review(info)
            } else {
              credentials(key)
            }
          } else {
            target
          }
        }
      }.formStyle(.grouped).scrollContentBackground(.hidden).disabled(progress != nil)
      if let issue {
        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(DS.fault)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let progress {
        HStack {
          ProgressView().controlSize(.small)
          Text(progress)
        }
      } else if !results.isEmpty {
        Button(tr("Готово", "Done")) { dismiss() }
          .buttonStyle(DSButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
      } else {
        HStack {
          Button(tr("Отмена", "Cancel")) {
            clear()
            dismiss()
          }.buttonStyle(DSButtonStyle(primary: false)).keyboardShortcut(.cancelAction)
          if key != nil {
            Button(tr("Назад", "Back")) {
              issue = nil
              if info != nil { info = nil } else { clear() }
            }.buttonStyle(DSButtonStyle(primary: false))
          }
          Spacer()
          if let key {
            if let managed {
              Button(action.title) { confirming = true }
                .buttonStyle(DSButtonStyle(primary: true)).disabled(!ready)
                .alert(action.title + " · " + managed.host, isPresented: $confirming) {
                  Button(tr("Отмена", "Cancel"), role: .cancel) {}
                  Button(
                    action.title,
                    role: action == .remove || action == .reinstall ? .destructive : nil
                  ) {
                    maintain(managed, key)
                  }
                } message: {
                  Text(impact)
                }
            } else if let info {
              Button(tr("Ещё VPS", "Add VPS")) {
                queue.append(job(key, info))
                clear()
                host = ""
                sshPort = "22"
                user = "root"
              }.buttonStyle(DSButtonStyle(primary: false))
              Button(tr("Установить все три", "Install all three") + " · \(queue.count + 1) VPS") {
                install(queue + [job(key, info)])
              }.buttonStyle(DSButtonStyle(primary: true))
            } else {
              Button(tr("Проверить сервер", "Inspect server")) { inspect(key) }
                .buttonStyle(DSButtonStyle(primary: true)).disabled(!ready).keyboardShortcut(
                  .defaultAction)
            }
          } else {
            Button(tr("Получить ключ SSH", "Get SSH host key"), action: scan)
              .buttonStyle(DSButtonStyle(primary: true)).disabled(host.isEmpty || user.isEmpty)
              .keyboardShortcut(.defaultAction)
          }
        }
      }
    }.padding(20).frame(width: 640, height: 580).dsSheet()
      .interactiveDismissDisabled(progress != nil)
      .onAppear { if let managed { host = managed.host } }
      .onDisappear {
        clear()
        queue.removeAll()
      }
  }

  @ViewBuilder private var target: some View {
    if let managed {
      Section {
        LabeledContent("VPS", value: managed.host)
        TextField(tr("Порт SSH", "SSH port"), text: $sshPort).font(DS.mono)
        TextField(tr("Пользователь SSH", "SSH user"), text: $user)
        Picker(tr("Действие", "Action"), selection: $action) {
          ForEach(VPSAction.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Text(impact).foregroundStyle(DS.warning)
      }
    } else {
      deploymentTarget
    }
  }

  private var impact: String {
    action == .remove
      ? tr(
        "Службы и ключи Nest Relay на VPS будут удалены. Локальные профили останутся, но перестанут работать.",
        "Nest Relay services and keys on the VPS will be removed. Local profiles will remain but stop working."
      )
      : tr(
        "Действие затронет все три протокола Nest Relay на VPS. Соединения могут прерваться.",
        "This affects all three Nest Relay protocols on the VPS. Connections may drop.")
  }

  @ViewBuilder private var queued: some View {
    if !queue.isEmpty {
      Section(tr("Проверены · ожидают установки", "Inspected · pending installation")) {
        ForEach(queue.indices, id: \.self) { index in
          let job = queue[index]
          HStack {
            VStack(alignment: .leading) {
              Text("\(job.login.user)@\(job.login.host) · SSH \(String(job.login.port))")
              Text(
                "TCP \(String(job.request.port)) · \(job.request.sni) · UDP \(String(job.request.hyPort)), \(String(job.request.awgPort))"
              )
              .font(DS.caption)
              if !job.info.hasDocker {
                Text(tr("Установить Docker", "Install Docker")).foregroundStyle(DS.warning)
              }
            }
            Spacer()
            Button(tr("Убрать", "Remove")) { queue.remove(at: index) }
          }
        }
        if key == nil {
          Button(tr("Вернуться к установке", "Return to installation")) {
            let last = queue.removeLast()
            request = last.request
            host = last.login.host
            sshPort = String(last.login.port)
            user = last.login.user
            tcp = String(request.port)
            hy = String(request.hyPort)
            awg = String(request.awgPort)
            key = last.key
            verified = true
            info = last.info
            secret = last.login.secret
            sudoPassword = last.login.sudoPassword
            identity = last.login.key
            switch last.login.key {
            case .file: method = .file
            case .pasted: method = .paste
            case nil: method = .password
            }
            issue = nil
          }
        }
      }
    }
  }

  @ViewBuilder private var report: some View {
    Section(tr("Результаты", "Results")) {
      ForEach(results.indices, id: \.self) { index in
        let item = results[index]
        Label(item.host, systemImage: item.failed ? "exclamationmark.triangle" : "checkmark.circle")
          .foregroundStyle(item.failed ? DS.fault : DS.ok)
        Text(item.detail).textSelection(.enabled)
      }
    }
    if managed == nil {
      Text(
        tr(
          "Примените черновик, чтобы сохранить добавленные профили. Перед повторной установкой проверьте состояние VPS.",
          "Apply the draft to save added profiles. Check VPS state before retrying installation."))
    }
  }

  @ViewBuilder private var deploymentTarget: some View {
    Section {
      TextField(tr("Адрес VPS", "VPS address"), text: $host, prompt: Text("IP / DNS"))
      TextField(tr("Порт SSH", "SSH port"), text: $sshPort).font(DS.mono)
      TextField(tr("Пользователь SSH", "SSH user"), text: $user)
    } header: {
      Text(
        tr(
          "Чистая установка Debian или Ubuntu · x86_64 · TUN",
          "Clean Debian or Ubuntu · x86_64 · TUN"))
    }
    Section {
      TextField("VLESS REALITY · TCP", text: $tcp)
      TextField("REALITY · SNI", text: $request.sni)
      TextField("Hysteria 2 · UDP", text: $hy)
      TextField("AmneziaWG 3.1 · UDP", text: $awg)
    } header: {
      Text(tr("Порты и параметры протоколов", "Ports and protocol settings"))
    }
    Section {
      Toggle(
        tr(
          "Разрешить установку Docker, если он отсутствует",
          "Allow Docker installation if missing"), isOn: $request.installDocker
      ).toggleStyle(RelaySwitchStyle())
      Text(
        tr(
          "Для AmneziaWG нужен Docker. Установка docker.io через apt изменит сеть VPS. Пакеты и системные изменения сохранятся даже при откате Nest Relay.",
          "AmneziaWG requires Docker. Installing docker.io via apt changes VPS networking. Packages and system changes persist after Nest Relay rollback."
        )
      ).foregroundStyle(DS.muted).font(DS.caption)
    }
  }

  @ViewBuilder private func credentials(_ key: SSHServerKey) -> some View {
    Section {
      LabeledContent(tr("Отпечаток", "Fingerprint")) {
        Text(key.fingerprint).font(DS.mono).textSelection(.enabled)
      }
      if key.trusted {
        Label(
          tr("Ключ совпадает с сохранённым", "Matches the saved host key"),
          systemImage: "checkmark.shield"
        ).foregroundStyle(DS.ok)
      } else {
        Toggle(
          tr(
            "Отпечаток совпадает с указанным в панели хостинга. Я доверяю ключу.",
            "I verified this fingerprint with my provider and trust this key"),
          isOn: $verified
        ).toggleStyle(RelaySwitchStyle())
      }
    } header: {
      Text("\(user)@\(key.host) · SSH \(String(key.port))")
    }
    Section {
      Picker(tr("Вход", "Sign in"), selection: $method) {
        Text(tr("Пароль", "Password")).tag(LoginMethod.password)
        Text(tr("Файл ключа", "Key file")).tag(LoginMethod.file)
        Text(tr("Вставить ключ", "Paste key")).tag(LoginMethod.paste)
      }.pickerStyle(.segmented).onChange(of: method) {
        discardIdentity()
        pasteFocused = method == .paste
      }
      if method == .file {
        LabeledContent(tr("Закрытый ключ", "Private key")) {
          Button {
            let panel = NSOpenPanel()
            panel.showsHiddenFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let url = panel.url {
              discardIdentity()
              identity = .file(url)
            }
          } label: {
            if case .file(let url) = identity {
              Text(url.lastPathComponent)
            } else {
              Text(tr("Выбрать файл…", "Choose file…"))
            }
          }.lineLimit(1)
        }
      }
      if method == .paste {
        VStack(alignment: .leading, spacing: 9) {
          HStack(spacing: 10) {
            Button(action: pasteKey) {
              Label(
                identity == nil
                  ? tr("Вставить из буфера", "Paste from clipboard")
                  : tr("Заменить ключ", "Replace key"), systemImage: "doc.on.clipboard")
            }
            .buttonStyle(DSButtonStyle()).focused($pasteFocused)
            .onPasteCommand(of: [.plainText]) { _ in pasteKey() }
            if case .pasted = identity {
              Label(tr("Ключ вставлен", "Key pasted"), systemImage: "checkmark.circle")
                .foregroundStyle(DS.ok)
              Spacer()
              Button(tr("Убрать", "Remove")) { discardIdentity() }.buttonStyle(DSButtonStyle())
            }
          }
          Text(
            tr(
              "Скопируйте закрытый ключ целиком, включая строки BEGIN и END. Содержимое останется скрытым.",
              "Copy the entire private key, including the BEGIN and END lines. Its contents stay hidden."
            )
          )
          .font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
        }
      }
      SecureField(
        method != .password
          ? tr("Парольная фраза ключа, если задана", "Key passphrase, if set")
          : tr("Пароль SSH", "SSH password"), text: $secret)
      if user != "root" {
        SecureField(
          tr("Пароль sudo, если нужен", "sudo password, if required"), text: $sudoPassword)
      }
    }.disabled(!key.trusted && !verified)
    Section {
      Text(
        tr(
          "Nest Relay сохранит открытый ключ сервера на Mac. Пароли и закрытый ключ клиента не сохраняются. Проверка ОС, портов и прав не запускает установку.",
          "Nest Relay saves the server’s public key on this Mac. Passwords and your private key file are not saved. Checking the OS, ports and privileges does not start installation."
        )
      ).foregroundStyle(DS.muted)
    }
  }

  @ViewBuilder private func review(_ info: VPSInfo) -> some View {
    Section {
      LabeledContent(host, value: "\(info.os) · \(info.arch) · \(info.freeMB) " + tr("МБ", "MB"))
      LabeledContent("VLESS REALITY", value: "TCP \(tcp) · \(request.sni)")
      LabeledContent("Hysteria 2", value: "UDP \(hy) · TLS")
      LabeledContent("AmneziaWG 3.1", value: "UDP \(awg) · relay-awg")
    } header: {
      Text(
        tr("Проверьте адрес и доступность портов извне", "Check the address and public port access")
      )
    }
    Section {
      Text(
        tr(
          "Nest Relay добавит службу Xray 26.11.9 в systemd и контейнер relay-awg в Docker. Публикация UDP-порта Docker может обойти UFW. Проверьте сетевой экран хостинга.",
          "Nest Relay will add an Xray 26.11.9 systemd service and the relay-awg Docker container. Published Docker ports can bypass UFW. Check your provider firewall."
        ))
      if !info.hasDocker {
        Label(
          tr(
            "Будет установлен docker.io. При откате Docker и изменения сети VPS останутся.",
            "docker.io will be installed. Docker and its VPS network changes will persist after rollback."
          ),
          systemImage: "exclamationmark.triangle"
        ).foregroundStyle(DS.warning)
      }
      Text(
        tr(
          "Mac проверит все выходы через ipify по HTTPS. Сервис увидит IP выходов. Для подтверждения достаточно одного успешного ответа. Без подтверждения через 15 минут запустится откат.",
          "This Mac will check all routes via HTTPS to ipify, which sees their exit IPs. One successful check is enough to confirm installation. Without confirmation, rollback starts after 15 minutes."
        ))
      Label(
        tr(
          "Сохраните три профиля после проверки. Примените черновик с выбранным маршрутом или экспортируйте зашифрованную копию.",
          "Save all three profiles after verification. Apply the draft with your chosen route or export an encrypted backup."
        ), systemImage: "lock.doc"
      ).fontWeight(.medium)
    }
  }

  private func discardIdentity() {
    secret = ""
    identity = nil
    issue = nil
  }

  private func pasteKey() {
    guard method == .paste, progress == nil, let key, key.trusted || verified else { return }
    discardIdentity()
    do {
      guard let text = NSPasteboard.general.string(forType: .string) else {
        throw RelayError(
          tr(
            "В буфере обмена нет текста. Скопируйте закрытый ключ SSH.",
            "No text on the clipboard. Copy your SSH private key."))
      }
      identity = .pasted(try PastedSSHKey(text))
    } catch { issue = displayError(error) }
  }

  private func clear() {
    // A different host or a retry must get a fresh transaction and fresh node credentials.
    let sni = request.sni
    request = VPSRequest()
    request.sni = sni
    secret = ""
    sudoPassword = ""
    identity = nil
    verified = false
    key = nil
    info = nil
  }

  private func scan() {
    let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard addressOK(address), let port = Int(sshPort), (1...65535).contains(port),
      let vless = Int(tcp), let hysteria = Int(hy), let amnezia = Int(awg),
      [vless, hysteria, amnezia].allSatisfy({ (1...65535).contains($0) }),
      hysteria != amnezia, managed != nil || vless != port, addressOK(request.sni),
      request.sni.contains("."),
      request.sni.last?.isLetter == true, !request.sni.contains(":")
    else {
      issue = tr(
        "Проверьте адрес, SNI и порты. Порты одного транспорта должны отличаться.",
        "Check the address, SNI and ports. Ports on the same transport must differ.")
      return
    }
    guard !queue.contains(where: { $0.login.host.lowercased() == address.lowercased() }) else {
      issue = tr("VPS уже в очереди.", "VPS already queued.")
      return
    }
    host = address
    request.port = vless
    request.hyPort = hysteria
    request.awgPort = amnezia
    run(tr("Получение ключа SSH…", "Getting SSH host key…")) {
      try SSH.scan(host: address, port: port)
    } success: {
      key = $0
    }
  }

  private func login(_ key: SSHServerKey) -> SSHLogin {
    SSHLogin(
      host: key.host, port: key.port, user: user, key: identity,
      secret: secret, sudoPassword: sudoPassword)
  }

  private func inspect(_ key: SSHServerKey) {
    guard ready else { return }
    let login = login(key)
    let plan = request
    run(tr("Проверка сервера…", "Inspecting server…")) {
      if !key.trusted { try SSH.trust(key) }
      return try plan.inspect(login: login, key: key)
    } success: {
      info = $0
    }
  }

  private func job(_ key: SSHServerKey, _ info: VPSInfo) -> VPSJob {
    VPSJob(request: request, login: login(key), key: key, info: info)
  }

  private func install(_ jobs: [VPSJob]) {
    let hosts = jobs.map { $0.login.host }
    discardIdentity()
    sudoPassword = ""
    queue.removeAll()
    run(
      tr("Установка и проверка выходов…", "Installing and testing routes…") + " · \(jobs.count) VPS"
    ) {
      VPSBatch.install(jobs)
    } success: { outcomes in
      clear()
      let nodes = outcomes.flatMap(\.nodes)
      if !nodes.isEmpty { onAdd(nodes) }
      for (host, result) in zip(hosts, outcomes) {
        let detail =
          result.error
          ?? result.nodes.map {
            $0.protocolName + " · "
              + ($0.verifiedAtInstall == true
                ? tr("проверен", "verified") : tr("нет ответа", "no response"))
          }.joined(separator: "\n")
        results.append((host, detail, result.error != nil))
      }
    }
  }

  private func maintain(_ node: Node, _ key: SSHServerKey) {
    guard ready else { return }
    let login = login(key)
    let selected = action
    clear()
    run(selected.title + "…") {
      if !key.trusted { try SSH.trust(key) }
      try VPSMaintenance.perform(action: selected, node: node, login: login, key: key)
    } success: { _ in
      results.append(
        (
          node.host,
          selected.title + " · "
            + tr(
              "Выполнено. Локальные профили сохранены.",
              "Completed. Local profiles retained."), false
        ))
    }
  }

  private func run<T>(
    _ status: String, operation: @escaping @Sendable () throws -> T,
    success: @escaping (T) -> Void
  ) {
    guard progress == nil else { return }
    progress = status
    issue = nil
    Task {
      defer { progress = nil }
      do {
        let value = try await Task.detached(priority: .userInitiated, operation: operation).value
        success(value)
      } catch {
        let message =
          (error as? RelayError)?.errorDescription
          ?? tr("Не удалось выполнить операцию.", "Operation failed.")
        discardIdentity()
        sudoPassword = ""
        issue = message
      }
    }
  }
}

#if RELAY_PREVIEW
  extension DeployView {
    static func pastedKeyPreview(server: SSHServerKey) -> DeployView {
      var view = DeployView(onAdd: { _ in })
      view._key = State(initialValue: server)
      view._verified = State(initialValue: true)
      view._user = State(initialValue: "deploy")
      view._method = State(initialValue: .paste)
      return view
    }
  }
#endif
