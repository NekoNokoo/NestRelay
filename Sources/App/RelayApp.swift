import AppKit
import SwiftUI
import UserNotifications

enum Page: Int, CaseIterable, Identifiable {
  case overview, routes, nodes, clients, traffic, diagnostics, logs, settings, mobile
  var id: Int { rawValue }
  var title: String {
    [
      tr("Обзор", "Overview"), tr("Маршруты", "Routes"), tr("Узлы", "Nodes"),
      tr("Клиенты", "Clients"),
      tr("Трафик", "Traffic"), tr("Диагностика", "Diagnostics"), tr("Журнал", "Logs"),
      tr("Настройки", "Settings"), tr("Управление с телефона", "Phone access"),
    ][id]
  }
  var symbol: String {
    [
      "rectangle.grid.2x2", "point.3.connected.trianglepath.dotted", "server.rack",
      "laptopcomputer.and.iphone",
      "chart.xyaxis.line", "waveform.path.ecg", "list.bullet.rectangle", "gearshape", "iphone",
    ][id]
  }
}

func bytes(_ value: Int64) -> String {
  RelayLanguage.bytes(value)
}

@MainActor final class Dashboard: ObservableObject {
  @Published var draft = Gateway()
  @Published var saved: Gateway?
  @Published var page: Page? = .overview
  @Published var status = "Stopped"
  @Published var health: AutoPicker?
  @Published var active = ""
  @Published var logs = [String]()
  @Published var stats = TrafficSnapshot()
  @Published var busy = false
  @Published var issue: String?
  @Published var report = [String]()
  @Published var checking = false
  @Published var exitIP = ""
  @Published var ready = false
  @Published var latency: Int?
  @Published var started: Date?
  var running: Bool { status == "Running" }
  var dirty: Bool { draft != saved }
  var stateText: String {
    switch status {
    case "Running": return tr("Работает", "Running")
    case "Stopped": return tr("Остановлен", "Stopped")
    case "Restarting": return tr("Перезапуск", "Restarting")
    default: return tr("Нет связи", "Offline")
    }
  }

  func load() {
    do {
      saved = try Control.load()
      draft = try saved ?? Gateway.create(engine: Control.engine)
      ready = true
      refresh()
      diagnose(false)
    } catch { issue = displayError(error) }
  }
  private var notifiedChange: Gateway?
  func refresh() {
    if ready, !busy, let current = try? Control.load(), current != saved {
      if !dirty {
        saved = current
        draft = current
        notifiedChange = nil
      } else if notifiedChange != current {
        notifiedChange = current
        issue = tr("Маршрут изменён с другого устройства. Черновик сохранён. Сбросьте его, чтобы загрузить актуальные настройки.",
                   "Another device changed the route. Your draft is intact. Discard it to reload current settings.")
      }
    }
    let was = running
    let last = active
    let newStatus = Control.status()
    if newStatus != status { status = newStatus }
    let state = Control.store.state
    if health != state?.health { health = state?.health }
    let newActive = state?.route ?? saved?.route ?? ""
    if newActive != active { active = newActive }
    let events = Control.logs()
    if events != logs { logs = events }
    if was && (active != last || !running) && UserDefaults.standard.bool(forKey: "notifications") {
      let content = UNMutableNotificationContent()
      content.title = "Nest Relay · " + stateText
      content.body =
        running
        ? saved?.title(active) ?? "" : tr("Проверьте состояние службы", "Check service status")
      UNUserNotificationCenter.current().add(
        .init(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    if was != running || active != last {
      exitIP = ""
      latency = nil
    }
    if let pid = state?.pid, running {
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
        let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
        if start != started { started = start }
      }
    } else if started != nil {
      started = nil
    }
  }
  func monitor() async {
    var tick = 0
    while !Task.isCancelled {
      refresh()
      if running || tick == 0,
        let snapshot = await Task.detached(operation: {
          try? TrafficStore(root: Control.root).snapshot()
        }).value
      {
        stats = snapshot
      }
      if tick % 8 == 0, running,
        let node = saved?.nodes.first(where: { $0.tag == active && !$0.isUDP })
      {
        latency = await Diagnostics.latency(host: node.host, port: node.port)
      }
      tick += 1
      try? await Task.sleep(for: .seconds(4))
    }
  }
  func perform<T>(_ job: @escaping () throws -> T, done: @escaping (T) -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      do {
        let result = try await Task.detached(operation: job).value
        done(result)
      } catch { issue = displayError(error) }
      busy = false
    }
  }
  func selectExit(_ node: Node) {
    guard draft.nodes.contains(node) else { return }
    chooseRoute(node.tag)
  }
  func chooseRoute(_ tag: String) {
    guard !busy else { return }
    let immediate = running && !dirty
    draft.connect(tag, client: nil)
    if immediate && dirty { apply() }
  }
  func chooseAuto(_ scope: String) {
    guard !busy else { return }
    let immediate = running && !dirty
    draft.enableAuto(scope)
    if immediate && dirty { apply() }
  }

  func apply() {
    let value = draft
    let expected = saved
    perform({
      _ = try value.config()
      try Control.apply(value, expected: expected)
    }) {
      VPSRequest.acknowledge(value)
      self.saved = value
      self.exitIP = ""
      self.refresh()
    }
  }
  func stop() { perform({ try Control.stop() }) { self.refresh() } }
  func diagnose(_ external: Bool) {
    guard !checking else { return }
    checking = true
    let g = draft
    let node = g.nodes.first { $0.tag == (running && !dirty ? active : g.route) && !$0.isUDP }
    Task {
      report = await Diagnostics.report(
        host: g.listen, port: g.port, remoteHost: node?.host, remotePort: node?.port,
        external: external, ingressHost: g.host)
      checking = false
    }
  }
}

#if !RELAY_PREVIEW
  @main
#endif
struct RelayApp: App {
  @StateObject private var model = Dashboard()
  @Environment(\.openWindow) private var openWindow
  @AppStorage("language") private var language = "ru"
  @AppStorage("appearance") private var appearance = "auto"
  private var theme: ColorScheme? {
    appearance == "auto" ? nil : appearance == "dark" ? .dark : .light
  }
  var body: some Scene {
    Window("Nest Relay", id: "relay") {
      Shell().environmentObject(model)
        .frame(minWidth: 865, minHeight: 600)
        .preferredColorScheme(theme)
        .environment(\.locale, RelayLanguage.locale)
        .onChange(of: language) {
          model.report = []
          model.issue = nil
        }
        .onAppear { if !model.ready { model.load() } }
        .task { await model.monitor() }
        .id(language)
    }.windowStyle(.hiddenTitleBar).defaultSize(width: 1090, height: 738)
    MenuBarExtra {
      Text("Nest Relay · " + model.stateText)
      if let g = model.saved {
        Text(
          g.title(model.active) + " · " + Page.clients.title + " "
            + String(g.clients.filter(\.enabled).count))
        if model.running {
          Text(
            "↓ " + bytes(model.stats.speed.down) + tr("/с  ↑ ", "/s  ↑ ")
              + bytes(model.stats.speed.up) + tr("/с", "/s"))
          Menu(Page.routes.title) {
            ForEach(g.nodes) { node in
              Button {
                model.selectExit(node)
              } label: {
                if node.tag == model.active {
                  Label(node.name, systemImage: "checkmark")
                } else {
                  Text(node.name)
                }
              }.disabled(node.tag == g.route && model.active == node.tag)
            }
          }.disabled(model.dirty || model.busy || g.nodes.isEmpty)
        }
        Button(model.running ? tr("Остановить", "Stop") : tr("Запустить", "Start")) {
          if model.running { model.stop() } else { model.apply() }
        }.disabled(model.busy || (!model.running && model.dirty))
      }
      Divider()
      Button(tr("Открыть Nest Relay", "Open Nest Relay")) {
        openWindow(id: "relay")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button(tr("Завершить интерфейс", "Quit interface")) { NSApp.terminate(nil) }.keyboardShortcut(
        "q")
    } label: {
      Image(systemName: model.running ? "arrow.triangle.swap" : "circle.dashed")
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
          if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            model.refresh()
            if model.running {
              Task {
                model.stats = await Task.detached {
                  (try? TrafficStore(root: Control.root).snapshot()) ?? TrafficSnapshot()
                }.value
              }
            }
          }
        }
    }
  }
}

func displayError(_ error: Error) -> String {
  if let detail = (error as? LocalizedError)?.errorDescription { return detail }
  if error is DecodingError {
    return tr(
      "Не удалось прочитать данные. Проверьте формат и версию файла.",
      "Unable to read this data. Check the file format and version.")
  }
  if error is EncodingError {
    return tr("Не удалось подготовить данные для сохранения.", "Could not prepare data for saving.")
  }
  let system = error as NSError
  if system.domain == NSCocoaErrorDomain {
    switch system.code {
    case NSFileReadNoSuchFileError:
      return tr("Файл не найден. Выберите его заново.", "File not found. Select the file again.")
    case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
      return tr(
        "Нет доступа к файлу. Проверьте права доступа.",
        "Cannot access the file. Check permissions.")
    case NSFileWriteOutOfSpaceError:
      return tr("Недостаточно места на диске.", "Not enough disk space.")
    default: break
    }
  }
  return tr("Системная ошибка", "System error") + " · " + system.domain + " " + String(system.code)
}

struct Shell: View {
  @EnvironmentObject var model: Dashboard
  var current: Page { model.page ?? .overview }
  var body: some View {
    VStack(spacing: 0) {
      DragStrip().frame(height: 28).overlay(
        Text("Nest Relay").font(DS.caption).foregroundStyle(.white.opacity(0.74)).allowsHitTesting(
          false)
      )
      HStack(spacing: 0) {
        VStack(spacing: 6) {
          ForEach(Page.allCases.filter { $0 != .settings }) { page in
            if page == .mobile { Spacer(minLength: 12) }
            RailButton(page: page, selected: current == page) { model.page = page }
              .padding(.top, [.routes, .traffic].contains(page) ? 12 : 0)
          }
          RailButton(page: .settings, selected: current == .settings) { model.page = .settings }
        }.padding(.vertical, 12).frame(width: 50)
        // Keep the outer controls sized by the window even if a document is very large.
        GeometryReader { area in
          VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { viewport in
              pageContent.frame(
                width: max(0, viewport.size.width - 40), height: max(0, viewport.size.height - 36),
                alignment: .topLeading
              )
              .clipped().padding(.horizontal, 20).padding(.vertical, 18)
            }.background(DS.surface).clipped().disabled(model.busy)
          }.frame(width: area.size.width, height: area.size.height)
            .background(DS.canvas).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
      }.padding([.bottom, .trailing], 10)
    }
    .font(DS.body).foregroundStyle(DS.ink).tint(DS.ink)
    .background(DS.frame).ignoresSafeArea(.container, edges: .top)
    .alert(
      tr("Не удалось выполнить действие", "Action failed"),
      isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })
    ) {
      Button(tr("Понятно", "OK")) { model.issue = nil }
    } message: {
      Text(model.issue ?? "")
    }
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var header: some View {
    HStack(spacing: 12) {
      Text(current.title).font(DS.title).accessibilityAddTraits(.isHeader)
      Label(
        model.stateText,
        systemImage: model.running
          ? "checkmark.circle.fill"
          : model.status == "Stopped" ? "pause.circle" : "exclamationmark.circle"
      )
      .font(DS.text(12, .semibold)).foregroundStyle(
        model.running ? DS.ok : model.status == "Stopped" ? DS.muted : DS.warning
      )
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.running)
      Spacer(minLength: 6)
      if model.busy { ProgressView().controlSize(.small).tint(DS.brand) }
      if model.dirty && model.ready && model.saved != nil {
        ViewThatFits(in: .horizontal) {
          Text(tr("Есть изменения", "Unsaved changes")).font(DS.caption).foregroundStyle(DS.warning)
          Image(systemName: "pencil").foregroundStyle(DS.warning)
        }
        Button {
          if let saved = model.saved { model.draft = saved }
        } label: {
          Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 26).contentShape(
            Rectangle())
        }.buttonStyle(.plain).help(tr("Отменить изменения", "Revert changes")).accessibilityLabel(
          tr("Отменить изменения", "Revert changes"))
      }
      if model.status != "Stopped" {
        Button {
          model.stop()
        } label: {
          Label(tr("Остановить", "Stop"), systemImage: "stop.fill")
        }
        .buttonStyle(DSButtonStyle())
      }
      if !model.running || model.dirty {
        Button {
          model.apply()
        } label: {
          Label(
            model.running ? tr("Применить", "Apply") : tr("Запустить", "Start"),
            systemImage: model.running ? "checkmark" : "play.fill")
        }.buttonStyle(DSButtonStyle(primary: true, accented: true)).keyboardShortcut(
          .return, modifiers: .command
        )
        .disabled(!model.ready)
      }
    }.padding(.horizontal, 20).frame(height: 56).disabled(model.busy)
  }

  @ViewBuilder private var pageContent: some View {
    switch current {
    case .overview: Overview()
    case .nodes: Nodes()
    case .clients: Clients()
    case .routes: RoutesView(gateway: $model.draft)
    case .traffic: TrafficView(gateway: model.saved ?? model.draft)
    case .diagnostics: DiagnosticsView()
    case .mobile:
      ScrollView { MobileSettings().font(DS.body) }
    case .settings: Preferences()
    case .logs: EventsView()
    }
  }
}
