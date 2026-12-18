import CoreImage.CIFilterBuiltins
import SwiftUI

struct Clients: View {
  @EnvironmentObject var model: Dashboard
  @State private var newName = ""
  @State private var sharing: Client?
  @State private var pending: Client?
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Panel(
          model.draft.clients.isEmpty
            ? tr("Добавьте первое устройство", "Add your first device")
            : tr("Новое устройство", "New device"), "plus.circle"
        ) {
          HStack(spacing: 12) {
            TextField(tr("Название устройства", "Device name"), text: $newName)
              .textFieldStyle(.roundedBorder).onSubmit(add)
            Button(tr("Добавить", "Add"), action: add)
              .buttonStyle(DSButtonStyle(primary: true))
              .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
          Text(
            tr(
              "Примените изменения, чтобы получить ссылку и QR-код. Отключение, смена ключей и отзыв профиля тоже вступают в силу после применения.",
              "Apply changes to get a link and QR code. Disabling, rotating credentials and revoking a profile also take effect on apply."
            )
          ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
        }
        ForEach($model.draft.clients) { $client in
          device($client)
        }
      }
    }
    .sheet(item: $sharing) { c in
      if let link = try? model.saved?.link(c) {
        ShareProfile(name: c.name, link: link)
      } else {
        VStack(spacing: 16) {
          Label(
            tr(
              "Не удалось создать ссылку. Проверьте настройки сервера.",
              "Could not create the link. Check the server settings."),
            systemImage: "exclamationmark.triangle"
          )
          .foregroundStyle(DS.fault)
          Button(tr("Закрыть", "Close")) { sharing = nil }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 380).dsSheet()
      }
    }
    .confirmationDialog(
      tr("Отозвать профиль при применении?", "Revoke this profile on apply?"),
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    ) {
      Button(tr("Отозвать", "Revoke"), role: .destructive) {
        guard let id = pending?.id else { return }
        if model.draft.clients.count == 1 {
          model.draft.clients[0].enabled = false
          model.draft.clients[0].user = UUID()
          model.draft.clients[0].proxy = nil
        } else {
          model.draft.clients.removeAll { $0.id == id }
        }
        if model.draft.regional?.client == id { model.draft.regional = nil }
        model.draft.rules.removeAll { $0.client == id }
      }
    } message: {
      Text(
        tr(
          "Последний профиль останется отключённым с новым UUID.",
          "The last profile is disabled and its UUID rotated."))
    }
  }

  private func device(_ binding: Binding<Client>) -> some View {
    let client = binding.wrappedValue
    return Panel(
      client.name.isEmpty ? tr("Без названия", "Untitled") : client.name,
      "laptopcomputer.and.iphone"
    ) {
      HStack(spacing: 16) {
        TextField(tr("Название", "Name"), text: binding.name)
          .textFieldStyle(.roundedBorder)
        Picker(tr("Маршрут", "Route"), selection: binding.route) {
          ForEach(["", "block", "direct"] + model.draft.nodes.map(\.tag), id: \.self) { tag in
            Text(model.draft.title(tag)).lineLimit(1).tag(tag)
          }
        }.frame(maxWidth: 280).help(model.draft.title(client.route))
        Toggle(tr("Доступ", "Access"), isOn: binding.enabled).toggleStyle(RelaySwitchStyle())
      }
      activity(client)
      Divider()
      LocalProxyEditor(client: binding, applied: !model.dirty)
      HStack {
        Button {
          sharing = client
        } label: {
          Label(tr("Ссылка и QR-код", "Link and QR code"), systemImage: "qrcode")
        }
        .buttonStyle(DSButtonStyle(primary: false))
        .disabled(!client.enabled || model.dirty)
        if !client.enabled {
          Label(tr("Доступ отключён", "Access disabled"), systemImage: "lock")
            .font(DS.caption).foregroundStyle(DS.muted)
        } else if model.dirty {
          Text(tr("Сначала примените изменения", "Apply changes first"))
            .font(DS.caption).foregroundStyle(DS.muted)
        }
        Spacer()
        Menu {
          Button(tr("Сменить UUID", "Rotate UUID")) {
            binding.wrappedValue.user = UUID()
            binding.wrappedValue.proxy?.password = UUID()
          }
          Button(tr("Сбросить счётчики", "Reset counters")) {
            let id = client.id
            model.perform({ try TrafficStore(root: Control.root).reset(client: id) }) {
              model.stats.clients[id] = nil
            }
          }.disabled(model.stats.clients[client.id] == nil)
          Divider()
          Button(tr("Отозвать профиль…", "Revoke profile…"), role: .destructive) {
            pending = client
          }
        } label: {
          Label(tr("Действия", "Actions"), systemImage: "ellipsis.circle")
        }.fixedSize()
      }
    }
  }

  private func activity(_ client: Client) -> some View {
    let traffic = model.stats.clients[client.id] ?? TrafficBytes()
    return HStack(spacing: 12) {
      Label {
        Text(client.created, style: .date)
      } icon: {
        Image(systemName: "calendar")
      }.help(tr("Дата добавления", "Date added"))
      if let seen = model.stats.lastSeen[client.id] {
        HStack(spacing: 4) {
          Text(tr("Активность", "Last seen"))
          Text(seen, style: .relative)
          Text(tr("назад", "ago"))
        }
      }
      Spacer(minLength: 0)
      Label(bytes(traffic.up), systemImage: "arrow.up").font(DS.mono)
        .accessibilityLabel(tr("Отправлено", "Uploaded") + " " + bytes(traffic.up))
      Label(bytes(traffic.down), systemImage: "arrow.down").font(DS.mono)
        .accessibilityLabel(tr("Получено", "Downloaded") + " " + bytes(traffic.down))
    }.font(DS.caption).foregroundStyle(DS.muted)
  }

  func add() {
    let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    model.draft.clients.append(Client(name: name))
    newName = ""
  }
}

struct ShareProfile: View {
  let name: String
  let link: String
  @Environment(\.dismiss) var dismiss
  @State private var info = ""
  var qr: CGImage? {
    let code = CIFilter.qrCodeGenerator()
    code.message = Data(link.utf8)
    code.correctionLevel = "M"
    guard let image = code.outputImage else { return nil }
    return CIContext().createCGImage(image, from: image.extent)
  }
  var body: some View {
    VStack(spacing: 16) {
      Text(name).font(DS.heading).lineLimit(2).truncationMode(.middle)
      if let qr {
        Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(
          width: 320, height: 320
        )
        .padding(24).background(.white, in: RoundedRectangle(cornerRadius: 12)).privacySensitive()
      } else {
        Text(tr("Слишком длинная ссылка для QR", "Link too long for QR"))
      }
      Text(
        tr(
          "Ссылка и QR дают доступ к вашему серверу.",
          "The link and QR grant access to your server.")
      ).font(DS.caption).foregroundStyle(DS.muted)
      if !info.isEmpty { Text(info) }
      HStack {
        Button(tr("Копировать VLESS", "Copy VLESS")) {
          let pb = NSPasteboard.general
          pb.clearContents()
          pb.setString(link, forType: .string)
          pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
          info = tr("Скопировано", "Copied")
        }
        Button(tr("Экспорт", "Export")) {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = "Relay.txt"
          if panel.runModal() == .OK, let url = panel.url {
            do {
              try ServiceStore.write(Data(link.utf8), to: url)
              info = tr("Сохранено", "Saved")
            } catch { info = displayError(error) }
          }
        }
        Spacer()
        Button(tr("Закрыть", "Close")) { dismiss() }.buttonStyle(DSButtonStyle(primary: true))
          .keyboardShortcut(.cancelAction)
      }.buttonStyle(DSButtonStyle(primary: false))
    }.padding(24).frame(width: 490).dsSheet()
  }
}

private struct LocalProxyEditor: View {
  @Binding var client: Client
  let applied: Bool
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Toggle(
        tr("Прокси на этом Mac", "Proxy on this Mac"),
        isOn: Binding(
          get: { client.proxy != nil }, set: { client.proxy = $0 ? LocalProxy(port: 10808) : nil })
      ).toggleStyle(RelaySwitchStyle())
      if let proxy = Binding($client.proxy) {
        HStack {
          Picker(tr("Протокол прокси", "Proxy protocol"), selection: proxy.kind) {
            Text("SOCKS5").tag("socks")
            Text("HTTP").tag("http")
          }.labelsHidden().frame(width: 108)
          Text("127.0.0.1").font(DS.mono)
          TextField(tr("Порт", "Port"), value: proxy.port, format: .number.grouping(.never))
            .textFieldStyle(
              .roundedBorder
            ).font(DS.mono).frame(width: 75)
          Text(tr("Логин · relay", "Login · relay"))
          Spacer()
          Button(copied ? tr("Скопировано", "Copied") : tr("Копировать пароль", "Copy password")) {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(proxy.wrappedValue.password.uuidString, forType: .string)
            pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
          }.buttonStyle(DSButtonStyle(primary: false)).disabled(!applied || !client.enabled)
        }
      }
    }
  }
}
