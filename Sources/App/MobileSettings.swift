import CoreImage
import SwiftUI

struct MobileSettings: View {
  private let admin = MobileAdmin(store: Control.store)
  @State private var snapshot: MobileSnapshot?
  @State private var address = ""
  @State private var prefix = "24"
  @State private var port = "9443"
  @State private var host = ""
  @State private var identities = [String: String]()
  @State private var identity = ""
  @State private var expanded = true
  @State private var confirming = false
  @State private var issue = ""
  @State private var code = ""
  @State private var image: CGImage?
  @State private var expires = Date.distantPast

  var body: some View {
    Panel(tr("Подключение и устройства", "Connection and devices"), "qrcode") {
      if let snapshot {
        if let config = snapshot.config {
          HStack {
            Text(config.origin).textSelection(.enabled)
            Spacer()
            Button(tr("Выключить", "Turn off"), role: .destructive) { confirming = true }
              .confirmationDialog(
                tr("Отключить панель и отозвать все сеансы?", "Disable access and revoke all sessions?"),
                isPresented: $confirming, titleVisibility: .visible
              ) {
                Button(tr("Выключить", "Turn off"), role: .destructive) {
                  perform { try admin.configure(nil) }
                }
              }
          }
          Text("\(config.address)/\(config.prefix)").font(DS.caption).foregroundStyle(DS.muted)
          access(snapshot, config)
        } else {
          DisclosureGroup(tr("Настроить HTTPS", "Set up HTTPS"), isExpanded: $expanded) {
            setup
          }
          .onChange(of: expanded) { _, open in
            if open { refreshIdentities() }
          }
        }
      }
      if !issue.isEmpty { Text(issue).font(DS.caption).foregroundStyle(DS.warning) }
    }
    .task {
      if admin.snapshot().config == nil { refreshIdentities() }
      while !Task.isCancelled {
        refresh()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    .onDisappear { clearInvite() }
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr(
        "Укажите частный IPv4 этого Mac и длину префикса разрешённой подсети. Телефон должен находить Mac по имени HTTPS и доверять сертификату для этого имени. QR-код не устанавливает сертификат.",
        "Enter this Mac’s private IPv4 and the allowed subnet prefix length. Your phone must resolve the HTTPS name and trust its certificate. The QR code does not install a certificate."
      )).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      HStack {
        Text("IPv4")
        TextField("192.168.1.10", text: $address)
        Text("/")
        TextField("24", text: $prefix).frame(width: 45)
          .accessibilityLabel(tr("Длина префикса", "Prefix length"))
        Text(tr("Порт", "Port"))
        TextField("9443", text: $port).frame(width: 70)
      }
      HStack {
        Text(tr("Имя HTTPS", "HTTPS name"))
        TextField("relay.example.com", text: $host)
      }
      HStack {
        Picker("TLS", selection: $identity) {
          Text(tr("Выберите удостоверение", "Select identity")).tag("")
          ForEach(identities.keys.sorted(), id: \.self) { key in
            Text("\(identities[key] ?? "") · \(key.prefix(10))").tag(key)
          }
        }
        Button(tr("Обновить", "Refresh")) { refreshIdentities() }
      }
      if identities.isEmpty {
        Text(tr(
          "Добавьте сертификат сервера с закрытым ключом в Связку ключей и обновите список.",
          "Add a server certificate with its private key to Keychain, then refresh the list."
        )).font(DS.caption).foregroundStyle(DS.warning)
      }
      Button(tr("Включить панель", "Enable panel")) {
        perform {
          let config = MobileConfig(
            address: address, prefix: Int(prefix) ?? -1, port: Int(port) ?? -1,
            host: host.lowercased(), identity: identity)
          try config.validate()
          try admin.configure(config)
          expanded = false
        }
      }.disabled(identity.isEmpty || address.isEmpty || host.isEmpty)
    }.padding(.top, 10)
  }

  @ViewBuilder
  private func access(_ state: MobileSnapshot, _ config: MobileConfig) -> some View {
    switch state.status {
    case "ready":
      Label(tr("Панель доступна", "Panel ready"), systemImage: "checkmark.circle")
        .foregroundStyle(DS.ok)
      if let pending = state.pending {
        Text(tr("Сверьте код на телефоне перед подтверждением", "Match the code on your phone before approving"))
        HStack {
          Text(String(pending.prefix(6))).font(.body.monospaced())
          Button(tr("Подтвердить", "Approve")) { perform { try admin.approve(pending) } }
        }
      } else {
        Button(tr("Создать одноразовый QR-код", "Create one-time QR code")) {
          perform {
            code = try admin.invite()
            expires = Date().addingTimeInterval(120)
            image = MobileQR.image(origin: config.origin, code: code)
          }
        }
        if !code.isEmpty {
          HStack {
            if let image {
              Image(decorative: image, scale: 1).interpolation(.none).resizable()
                .frame(width: 176, height: 176).padding(16).background(.white)
            }
            VStack(alignment: .leading, spacing: 8) {
              Text(tr("Сканируйте QR или введите код в приложении", "Scan or enter the code in the app"))
              Text(code).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
              Text(expires, style: .timer).foregroundStyle(DS.muted)
            }
          }.privacySensitive()
        }
      }
    case "starting": Text(tr("Запуск панели…", "Starting panel…"))
    case "failed":
      Text(tr("Проверьте адрес, порт и удостоверение TLS.", "Check the address, port and TLS identity."))
        .foregroundStyle(DS.warning)
    default: Text(tr("Для доступа запустите службу Relay.", "Start the Relay service to allow access."))
    }
    ForEach(state.devices, id: \.id) { device in
      HStack {
        Text(String(device.id.prefix(12))).font(.body.monospaced()).help(device.id)
        Text(device.created.formatted()).foregroundStyle(DS.muted)
        Spacer()
        Button(tr("Отозвать", "Revoke"), role: .destructive) {
          perform { try admin.revoke(device.id) }
        }
      }
    }
  }

  private func refreshIdentities() {
    #if !RELAY_PREVIEW
    identities = MobileConfig.identities()
    #endif
    if identities[identity] == nil { identity = "" }
  }

  private func clearInvite() {
    code = ""
    image = nil
  }

  private func refresh() {
    let next = admin.snapshot()
    if next.status != "ready" || next.pending != nil || Date() >= expires { clearInvite() }
    snapshot = next
  }

  private func perform(_ action: () throws -> Void) {
    issue = ""
    do { try action() } catch { issue = error.localizedDescription }
    refresh()
  }
}

enum MobileQR {
  static func image(origin: String, code: String) -> CGImage? {
    let message = Data((origin + "/#" + code).utf8)
    guard let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": message])?.outputImage
    else { return nil }
    let scaled = qr.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    return CIContext().createCGImage(scaled, from: scaled.extent)
  }
}
