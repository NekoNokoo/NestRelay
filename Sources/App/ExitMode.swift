import SwiftUI

struct ExitMode: View {
  @EnvironmentObject var model: Dashboard
  private var g: Gateway { model.draft }
  private var title: String {
    guard let scope = g.automatic else { return g.title(g.route) }
    return scope == "*" ? tr("Авто · все VPS", "Auto · all VPS") : tr("Авто · ", "Auto · ") + scope
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(tr("Выход", "Exit")).font(DS.text(13, .semibold))
        Menu {
          Button(tr("Авто · все VPS", "Auto · all VPS")) { model.chooseAuto("*") }
          ForEach(Set(g.nodes.map { $0.host.lowercased() }).sorted(), id: \.self) { host in
            Menu(host) {
              Button(tr("Авто на этом VPS", "Auto on this VPS")) { model.chooseAuto(host) }
              Divider()
              ForEach(g.nodes.filter { $0.host.lowercased() == host }) { node in
                Button(node.protocolName + " · " + node.name) { model.selectExit(node) }
              }
            }
          }
          Divider()
          Button(tr("Блокировать", "Block")) { model.chooseRoute("block") }
        } label: {
          Text(title).lineLimit(1)
        }.frame(maxWidth: 270).disabled(model.busy)
        Spacer()
        if model.running && !model.dirty, let summary = model.health?.summary(model.active) {
          Text(summary).font(DS.mono).foregroundStyle(DS.muted)
        }
      }
      Text(
        tr(
          "Авто проверяет HTTPS через каждый выход с помощью ipify раз в минуту. При отказе всех выходов основной маршрут блокируется.",
          "Auto checks HTTPS via ipify through each exit every minute. If all fail, the default route is blocked."
        )
      )
      .font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
    }
  }
}
