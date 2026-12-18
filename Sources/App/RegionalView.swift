import SwiftUI

struct RegionalView: View {
  let gateway: Gateway
  let update: (RegionalPolicy?) -> Void
  @State private var selection: RegionalList = .extended
  @State private var showingDomains = false
  @State private var client: UUID?
  private var list: RegionalList { gateway.regional?.list ?? selection }
  private var scope: UUID? { gateway.regional == nil ? client : gateway.regional?.client }
  private var enabled: Bool { gateway.regional != nil }
  private var domains: [String] { (try? list.domains()) ?? [] }
  private var changed: Bool { enabled && gateway.regional?.checksum != list.checksum }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Panel(tr("Российские сервисы через Mac", "Russian services via Mac"), "globe") {
          Toggle(
            tr("Выходить напрямую для доменов из списка", "Connect directly to listed domains"),
            isOn: Binding(
              get: { enabled },
              set: { on in
                selection = list
                client = scope
                update(on ? RegionalPolicy(list: list, client: scope) : nil)
              })
          ).toggleStyle(RelaySwitchStyle()).disabled(domains.isEmpty && !enabled)
          Text(
            tr(
              "Эти сайты и их поддомены увидят внешний IP Mac. Если Mac за рубежом или использует VPN, адрес может быть иностранным. Ручные правила имеют приоритет.",
              "Listed sites and subdomains see your Mac’s public IP. It may be foreign if your Mac is abroad or uses a VPN. Manual rules take priority."
            )
          )
          .foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
          Divider()
          Picker(
            tr("Список", "List"),
            selection: Binding(
              get: { list },
              set: { choice in
                selection = choice
                if enabled { update(RegionalPolicy(list: choice, client: scope)) }
              })
          ) {
            ForEach(RegionalList.allCases, id: \.self) { option in
              Text(option.title + " · " + String((try? option.domains().count) ?? 0)).tag(option)
            }
          }.pickerStyle(.segmented).disabled(changed)
          Picker(
            tr("Для кого", "Applies to"),
            selection: Binding(
              get: { scope },
              set: { value in
                client = value
                if enabled { update(RegionalPolicy(list: list, client: value)) }
              })
          ) {
            Text(tr("Все клиенты", "All clients")).tag(nil as UUID?)
            ForEach(gateway.clients) { c in Text(c.name).tag(Optional(c.id)) }
          }.disabled(changed)
          if domains.isEmpty || changed {
            Text(
              domains.isEmpty
                ? tr("Список не прошёл проверку.", "List verification failed.")
                : tr(
                  "Список изменился. Отключите прямой выход, проверьте список и включите заново.",
                  "The list changed. Turn off direct access, review the list and enable it again.")
            ).foregroundStyle(DS.fault)
          }
          HStack(spacing: 12) {
            Button {
              showingDomains = true
            } label: {
              Label(tr("Просмотреть домены", "Browse domains"), systemImage: "magnifyingglass")
            }.buttonStyle(DSButtonStyle(primary: false)).disabled(domains.isEmpty)
            Spacer()
            Link("UnRKN ↗", destination: URL(string: "https://github.com/UnRKN/ru-blocklist")!)
            Text("17.12.2026").font(DS.mono).foregroundStyle(DS.muted)
          }
        }
        Text(
          tr(
            "Если Nest Relay не видит домен, действует обычный маршрут. Для конкретного адреса откройте вкладку «Проверка».",
            "Unidentified domains use normal routing. Use Preview to check an address.")
        ).font(DS.caption).foregroundStyle(DS.muted)
      }
    }
    .sheet(isPresented: $showingDomains) {
      DomainBrowser(list: list, domains: domains)
    }
  }
}

// Keep the list’s intrinsic height out of the routes pane and its window size calculations.
private struct DomainBrowser: View {
  let list: RegionalList
  let domains: [String]
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""

  private var matches: [String] {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return search.isEmpty ? domains : domains.filter { $0.localizedCaseInsensitiveContains(search) }
  }

  var body: some View {
    let results = matches
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(tr("Домены", "Domains") + " · " + list.title).font(DS.heading)
        Spacer()
        Button(tr("Закрыть", "Close")) { dismiss() }
          .buttonStyle(DSButtonStyle(primary: false)).keyboardShortcut(.cancelAction)
      }
      HStack(spacing: 12) {
        TextField(tr("Найти домен", "Search domains"), text: $query).textFieldStyle(.roundedBorder)
        Text("\(results.count) / \(domains.count)").font(DS.mono).foregroundStyle(DS.muted)
      }
      List(results, id: \.self) { domain in
        Text(domain).font(DS.mono).textSelection(.enabled)
      }
      .listStyle(.plain)
      .overlay {
        if results.isEmpty {
          Text(tr("Домены не найдены", "No domains found")).foregroundStyle(DS.muted)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
    }
    .padding(24).frame(width: 560, height: 460).dsSheet()
  }
}
