import Foundation

final class MobileAPI {
  typealias Response = (Int, [String: String], Data)
  let admin: MobileAdmin
  let generation: UUID
  private var window = Date.distantPast
  private var requests = 0
  init(admin: MobileAdmin, generation: UUID) {
    self.admin = admin
    self.generation = generation
  }

  private func json(_ status: Int, _ object: [String: Any] = [:], cookie: String? = nil) -> Response
  {
    var headers = ["Content-Type": "application/json", "Cache-Control": "no-store"]
    if let cookie {
      headers["Set-Cookie"] =
        "__Host-relay=" + cookie + "; Path=/; Max-Age=2592000; Secure; HttpOnly; SameSite=Strict"
    }
    return (status, headers, (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
  }

  func handle(_ method: String, _ path: String, _ headers: [String: String], _ data: Data)
    -> Response
  {
    if Date().timeIntervalSince(window) > 60 {
      window = Date()
      requests = 0
    }
    requests += 1
    guard requests <= 360 else { return json(429) }
    do {
      let r = try admin.read()
      guard r.generation == generation, let config = r.config else { return json(403) }
      if method == "GET", let (mime, asset) = MobileWeb.asset(path) {
        return (
          200,
          [
            "Content-Type": mime, "Cache-Control": "no-store",
            "Content-Security-Policy":
              "default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
            "Referrer-Policy": "no-referrer",
          ], asset
        )
      }
      if method == "POST" {
        guard headers["origin"] == config.origin,
          headers["content-type"]?.split(separator: ";").first == "application/json"
        else { return json(403) }
        if path == "/pair" {
          let fields = try JSONDecoder().decode([String: String].self, from: data)
          guard let code = fields["code"], let browser = UUID(uuidString: fields["browser"] ?? "")
          else { return json(403) }
          let (token, number) = try admin.update { record in
            guard record.generation == generation else { throw POSIXError(.EPERM) }
            let token = try record.access.pair(code, browser: browser)
            return (token, String((record.access.pending ?? "").prefix(6)))
          }
          return json(token == nil ? 202 : 200, ["number": number], cookie: token)
        }
      }
      let cookie = headers["cookie"]?.components(separatedBy: ";").map {
        $0.trimmingCharacters(in: .whitespaces)
      }.first { $0.hasPrefix("__Host-relay=") }
      guard let cookie else { return json(401) }
      let token = String(cookie.dropFirst("__Host-relay=".count))
      guard r.access.valid(token) else { return json(401) }
      let csrf = hashText("csrf:" + token)
      guard let g = try admin.store.load(), let state = admin.store.state else { return json(503) }
      if method == "GET", path == "/status" {
        let speed =
          (try? TrafficStore(root: admin.store.root).snapshot(from: Date()))?.speed
          ?? TrafficBytes()
        var groups = [String: String]()
        let nodes = g.nodes.map { node -> [String: String] in
          let host = node.host.lowercased()
          if groups[host] == nil { groups[host] = "auto-" + node.tag }
          return [
            "id": node.tag, "group": groups[host]!, "server": node.host, "name": node.name,
            "proto": node.protocolName,
          ]
        }
        let active = state.route ?? "block"
        let mode = g.automatic.map { groups[$0] ?? "*" } ?? g.route
        var value: [String: Any] = [
          "nodes": nodes, "up": speed.up, "down": speed.down, "running": state.running,
          "busy": r.job != nil, "active": active, "version": try g.mobileVersion(), "mode": mode,
          "csrf": csrf,
        ]
        if let id = r.history.last {
          value["last"] = id.uuidString
          value["result"] = r.result
        }
        if let health = state.health, health.checked != .distantPast {
          value["ms"] = health.history[active]?.last ?? nil
          value["age"] = max(0, Int(-health.checked.timeIntervalSinceNow))
        } else if r.route == active, let checked = r.checked {
          value["age"] = max(0, Int(-checked.timeIntervalSinceNow))
          value["ms"] = r.latency
        }
        return json(200, value)
      }
      guard path == "/switch", method == "POST", headers["x-csrf"] == csrf else { return json(403) }
      var job = try JSONDecoder().decode(MobileJob.self, from: data)
      job.owner = hashText(token)
      job.deadline = Date().addingTimeInterval(30)
      return try admin.update { record in
        guard record.generation == generation, record.access.valid(token) else { return json(401) }
        if record.history.contains(job.id) { return json(202) }
        guard record.job == nil, state.running,
          let next = try? g.mobileChange(job.mode, version: job.version)
        else { return json(409) }
        job.target = try next.mobileVersion()
        record.job = job
        record.history = Array((record.history + [job.id]).suffix(256))
        record.result = "pending"
        return json(202)
      }
    } catch { return json(403) }
  }
}
