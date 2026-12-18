import AppKit
import SwiftUI

#if !RELAY_PREVIEW
  #error("Preview requires the isolated Relay test store.")
#endif

@main @MainActor struct Preview {
  static func navigate(_ model: Dashboard, _ width: CGFloat, _ height: CGFloat) {
    model.page = .overview
    let h = NSHostingView(
      rootView: Shell().environmentObject(model).frame(width: width, height: height))
    h.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = h
    w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    w.alphaValue = 0
    w.orderFrontRegardless()
    defer { w.orderOut(nil) }
    func update() {
      RunLoop.current.run(until: Date().addingTimeInterval(0.08))
      h.layoutSubtreeIfNeeded()
    }
    update()
    func click(_ x: CGFloat, _ y: CGFloat) {
      let pt = NSPoint(x: x, y: height - y)
      for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(
          with: type, location: pt, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        w.sendEvent(event)
      }
      update()
    }
    func segments(_ view: NSView) -> NSSegmentedControl? {
      if let pick = view as? NSSegmentedControl, pick.segmentCount == 4 { return pick }
      return view.subviews.lazy.compactMap(segments).first
    }
    click(25, 106)
    precondition(model.page == .routes)
    guard let pick = segments(h) else { preconditionFailure("Missing route section controls") }
    for segment in [2, 1, 3, 0, 2] {
      pick.selectedSegment = segment
      precondition(pick.sendAction(pick.action, to: pick.target))
      update()
      precondition(pick.selectedSegment == segment && pick.window === w)
      precondition(h.bounds.contains(pick.convert(pick.bounds, to: h)))
    }
    click(25, height - 76)
    precondition(model.page == .mobile)
    click(25, height - 38)
    precondition(model.page == .settings)
    click(25, 56)
    precondition(model.page == .overview)
    print("Navigation OK", Int(width), Int(height))
    w.contentView = nil
  }
  static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    defer { try? FileManager.default.removeItem(at: Control.root) }
    _ = DS.registered
    precondition(
      NSFont(name: "Manrope", size: 13) != nil && NSFont(name: "JetBrains Mono", size: 12) != nil)
    let domains = try RegionalList.extended.domains()
    precondition(domains.count == 1526)
    let model = Dashboard()
    var gateway = Gateway()
    gateway.clients = [Client(name: "iPhone"), Client(name: "MacBook Pro")]
    gateway.preventSleep = true
    gateway.regional = RegionalPolicy(list: .extended)
    let group = UUID()
    gateway.nodes = ["VLESS", "Hysteria 2", "AmneziaWG 3.1"].map {
      Node(name: $0 + " · vps.example.org", host: "vps.example.org", deployment: group)
    }
    gateway.nodes[1].hysteria = Hysteria(password: "", pin: "")
    gateway.nodes[2].amnezia = ""
    gateway.route = gateway.nodes[0].tag
    let regional = NSHostingController(
      rootView: RegionalView(gateway: gateway, update: { _ in }).frame(width: 760))
    let height = regional.view.fittingSize.height
    print("Regional panel", height, "pt")
    precondition(height < 470, "Domain list must not expand the routes editor")
    model.ready = true
    model.report = ["IPv4 · " + tr("Есть локальный адрес", "Local address found")]
    model.logs = [
      "2026-12-17T09:30:00Z Configuration accepted", "2026-12-17T09:31:00Z Engine started",
    ]
    let lang = RelayLanguage.isRussian ? "ru" : "en"
    for dark in [false, true] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
      app.appearance = appearance
      let prefix = lang + (dark ? "-dark-" : "-light-")
      func render<V: View>(
        _ content: V, _ name: String, _ width: CGFloat = 1090, _ height: CGFloat = 738
      ) throws {
        let h = NSHostingView(
          rootView: content.environmentObject(model).environment(\.locale, RelayLanguage.locale)
            .environment(\.colorScheme, dark ? .dark : .light).frame(width: width, height: height))
        h.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let w = NSWindow(
          contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = appearance
        w.contentView = h
        h.layoutSubtreeIfNeeded()
        precondition(h.bounds.width == width && h.bounds.height == height)
        let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
        h.cacheDisplay(in: h.bounds, to: rep)
        if name == "welcome" || name == "page-7" {
          // Inspect the actual rendered button or switch, excluding the sidebar.
          var green = 0
          let settings = name == "page-7"
          let top = settings ? rep.pixelsHigh / 3 : 0
          let left = settings ? rep.pixelsWide / 6 : rep.pixelsWide * 2 / 3
          for y in stride(from: top, to: rep.pixelsHigh - top, by: 2) {
            for x in stride(from: left, to: rep.pixelsWide, by: 2) {
              guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
              if c.greenComponent > 0.72 && c.greenComponent - c.redComponent > 0.32
                && c.greenComponent - c.blueComponent > 0.20
              {
                green += 1
              }
            }
          }
          print(prefix, name, green)
          precondition(green > (settings ? 15 : 200), "Missing green accent in " + name)
        }
        let data = rep.representation(using: .png, properties: [:])!
        precondition(data.count > 6000, "Empty screen: " + name)
        try data.write(to: URL(fileURLWithPath: ".cache/ui/" + prefix + name + ".png"))
        w.contentView = nil
      }
      model.saved = nil
      model.draft = Gateway()
      model.page = .overview
      model.status = "Stopped"
      try render(Shell(), "welcome")
      model.draft = gateway
      model.saved = gateway
      model.status = "Running"
      model.active = gateway.route
      model.latency = 47
      model.stats.speed = TrafficBytes(up: 315000, down: 4_500_000)
      model.stats.total = TrafficBytes(up: 1_230_000_000, down: 7_900_000_000)
      navigate(model, 1090, 738)
      navigate(model, 865, 600)
      for page in Page.allCases {
        model.page = page
        try render(Shell(), "page-\(page.id)", 865, 600)
        if page == .overview || page == .routes { try render(Shell(), "full-\(page.id)") }
      }
      model.draft.enableAuto("*")
      model.saved = model.draft
      var picker = AutoPicker()
      model.active = picker.choose([
        gateway.nodes[0].tag: 330, gateway.nodes[1].tag: 120, gateway.nodes[2].tag: nil,
      ])
      model.health = picker
      model.page = .overview
      try render(Shell(), "auto", 865, 600)
      model.page = .nodes
      try render(Shell(), "fleet")
      model.health = nil
      try render(DeployView(onAdd: { _ in }, managed: gateway.nodes[0]), "manage", 660, 600)
      try render(DeployView(onAdd: { _ in }), "deploy", 660, 600)
      let mockHost = try SSH.parse(
        "example.org ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f",
        host: "example.org", port: 22, root: Control.root)
      try render(DeployView.pastedKeyPreview(server: mockHost), "key", 660, 600)
      try render(
        RegionalView(gateway: gateway, update: { _ in }).padding(20).background(DS.surface).font(
          DS.body), "regional", 800, 490)
      print(prefix, "OK")
    }
  }
}
