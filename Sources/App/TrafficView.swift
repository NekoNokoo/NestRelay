import Charts
import SwiftUI

struct TrafficView: View {
  let gateway: Gateway
  @State private var period = 3600
  @State private var start = Date().addingTimeInterval(-86400)
  @State private var end = Date()
  @State private var snapshot = TrafficSnapshot()
  @State private var failed = false
  @State private var selected: Date?

  private var periods: [(Int, String)] {
    [
      (3600, tr("Час", "1 hour")), (86400, tr("24 часа", "24 hours")),
      (604800, tr("7 дней", "7 days")), (2_592_000, tr("30 дней", "30 days")),
      (0, tr("Период", "Custom")),
    ]
  }

  private struct Query: Equatable {
    let seconds: Int
    let start: Date
    let end: Date

    var bucket: Int {
      let duration = seconds == 0 ? end.timeIntervalSince(start) : Double(seconds)
      switch duration {
      case ...7200: return 60
      case ...86400: return 900
      case ...604800: return 7200
      default: return 21600
      }
    }
  }

  private var query: Query {
    Query(seconds: period, start: start, end: end)
  }

  private func refresh() async {
    let until = period == 0 ? end : Date()
    let since = period == 0 ? start : until.addingTimeInterval(-Double(period))
    let bucket = query.bucket
    do {
      let data = try await Task.detached(priority: .utility) {
        try TrafficStore(root: Control.root).snapshot(from: since, until: until, bucket: bucket)
      }.value
      guard !Task.isCancelled else { return }
      snapshot = data
      failed = false
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Picker(tr("Период", "Period"), selection: $period) {
          ForEach(periods, id: \.0) { Text($0.1).tag($0.0) }
        }.pickerStyle(.segmented).labelsHidden()
        if period == 0 {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) { dates }
            VStack(alignment: .leading) { dates }
          }
        }
        if failed {
          Label(
            tr(
              "Не удалось прочитать историю. Повторим через несколько секунд.",
              "Cannot read traffic history. Retrying in a few seconds."
            ),
            systemImage: "exclamationmark.triangle"
          ).foregroundStyle(DS.fault)
        } else {
          history
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 344), spacing: 16, alignment: .top)], spacing: 16
          ) {
            sources(
              Page.clients.title, icon: Page.clients.symbol,
              entries: gateway.clients.map { ($0.id, $0.name) }, totals: snapshot.clients,
              empty: tr(
                "Добавьте устройство в разделе «\(Page.clients.title)».",
                "Add a device in \(Page.clients.title)."))
            sources(
              Page.nodes.title, icon: Page.nodes.symbol,
              entries: gateway.nodes.map { ($0.id, $0.name) }, totals: snapshot.nodes,
              empty: tr(
                "Добавьте сервер в разделе «\(Page.nodes.title)».",
                "Add a server in \(Page.nodes.title)."))
          }
        }
        Text(
          tr(
            "Nest Relay хранит историю за 30 дней с точностью до минуты. Направления указаны со стороны клиента.",
            "Nest Relay keeps 30 days of history at one-minute resolution. Directions are relative to the client."
          )
        ).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
      }
      .font(DS.body)
      .environment(\.locale, RelayLanguage.locale)
    }
    .task(id: query) {
      selected = nil
      while !Task.isCancelled {
        await refresh()
        do { try await Task.sleep(for: .seconds(5)) } catch { break }
      }
    }
  }

  @ViewBuilder private var dates: some View {
    DatePicker(tr("С", "From"), selection: $start, in: min(end, Date() - 2_592_000)...end)
    DatePicker(tr("До", "To"), selection: $end, in: start...max(start, Date()))
  }

  private var received: String { tr("Получено", "Download") }
  private var sent: String { tr("Отправлено", "Upload") }

  private var history: some View {
    let hit = selected.flatMap { date in
      snapshot.points.min {
        abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
      }
    }
    let amounts = hit?.bytes ?? snapshot.total
    return Panel(tr("Объём трафика", "Traffic volume"), "chart.bar") {
      HStack(spacing: 16) {
        metric(
          hit == nil ? tr("Всего за период", "Period total") : tr("За интервал", "Interval total"),
          "sum", amounts.sum, DS.muted)
        metric(received, "arrow.down", amounts.down, DS.ink)
        metric(sent, "arrow.up", amounts.up, DS.ok)
      }
      if snapshot.total.sum == 0 {
        VStack(spacing: 8) {
          Image(systemName: "chart.xyaxis.line").font(.title).foregroundStyle(DS.muted)
          Text(tr("За этот период трафика нет", "No traffic in this period")).font(DS.heading)
          Text(
            tr(
              "Выберите другой период или подключите устройство к Nest Relay.",
              "Choose a different period or connect a device to Nest Relay."
            )
          ).font(DS.body).foregroundStyle(DS.muted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 144)
        .background(DS.canvas, in: RoundedRectangle(cornerRadius: 12))
      } else {
        plot(selection: hit?.date)
        HStack {
          Text("\(query.bucket / 60) " + tr("мин на столбец", "min per bar"))
          Spacer()
          if let hit {
            Text(hit.date, format: .dateTime.day().month().hour().minute())
            Button(tr("За весь период", "Show period")) { selected = nil }
              .buttonStyle(.link)
          } else {
            Text(tr("Выберите столбец для просмотра", "Select a bar for details"))
          }
        }.font(DS.caption).foregroundStyle(DS.muted)
      }
    }
  }

  private func metric(_ title: String, _ icon: String, _ value: Int64, _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Image(systemName: icon).foregroundStyle(tint).fontWeight(.bold).accessibilityHidden(true)
        Text(title).foregroundStyle(DS.muted)
      }.font(DS.caption)
      Text(bytes(value)).font(DS.number(20, .semibold)).foregroundStyle(DS.ink)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func plot(selection: Date?) -> some View {
    let time = tr("Время", "Time")
    return Chart {
      ForEach(snapshot.points, id: \.date) { point in
        BarMark(x: .value(time, point.date), y: .value(received, point.bytes.down))
          .foregroundStyle(DS.ink)
          .accessibilityValue(received + " " + bytes(point.bytes.down))
        BarMark(x: .value(time, point.date), y: .value(sent, point.bytes.up))
          .foregroundStyle(DS.ok)
          .accessibilityValue(sent + " " + bytes(point.bytes.up))
      }
      if let selection {
        RuleMark(x: .value(time, selection))
          .foregroundStyle(DS.muted).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
      }
    }
    .chartXSelection(value: $selected)
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: 6)) { _ in
        AxisValueLabel().font(DS.caption).foregroundStyle(DS.muted)
      }
    }
    .chartYAxis {
      AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(DS.line)
        AxisValueLabel {
          if let count = value.as(Double.self) {
            Text(bytes(Int64(count))).font(DS.caption).foregroundStyle(DS.muted)
          }
        }
      }
    }
    .frame(height: 180)
  }

  private func sources(
    _ title: String, icon: String, entries: [(id: UUID, name: String)],
    totals: [UUID: TrafficBytes],
    empty: String
  ) -> some View {
    let known = Set(entries.map(\.id))
    let removed = totals.filter { !known.contains($0.key) }.values.reduce(TrafficBytes(), +)
    return Panel(title, icon) {
      if entries.isEmpty && removed.sum == 0 {
        Text(empty).font(DS.body).foregroundStyle(DS.muted)
      } else {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
          GridRow {
            Text(tr("Имя", "Name")).frame(maxWidth: .infinity, alignment: .leading)
            Text(received).gridColumnAlignment(.trailing)
            Text(sent).gridColumnAlignment(.trailing)
          }.font(DS.caption).foregroundStyle(DS.muted)
          ForEach(entries, id: \.id) { entry in
            Divider().gridCellUnsizedAxes(.horizontal)
            row(entry.name, totals[entry.id] ?? TrafficBytes())
          }
          if removed.sum > 0 {
            Divider().gridCellUnsizedAxes(.horizontal)
            row(tr("Удалённые", "Removed"), removed)
          }
        }
      }
    }
  }

  private func row(_ name: String, _ amounts: TrafficBytes) -> some View {
    GridRow {
      Text(name).lineLimit(1).truncationMode(.middle).help(name)
      Text(bytes(amounts.down)).font(DS.mono).fixedSize()
      Text(bytes(amounts.up)).font(DS.mono).fixedSize()
    }
  }
}
