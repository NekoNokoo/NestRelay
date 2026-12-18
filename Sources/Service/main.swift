import Darwin
import Foundation

let resources = Control.engine.deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("Resources")
setenv("XRAY_LOCATION_ASSET", resources.path, 1)
let termination = DispatchSemaphore(value: 0)
signal(SIGTERM, SIG_IGN)
let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
source.setEventHandler { termination.signal() }
source.resume()

let store = Control.store
do { try store.prepare() } catch { exit(EXIT_FAILURE) }
// Keep the engine, private socket and on-disk transaction under one supervisor.
let lock = open(
  store.root.appendingPathComponent("service.lock").path,
  O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(EXIT_FAILURE) }

let service = Supervisor(store: store, engine: Control.engine)
let mobile = MobileController(store: store)
var poller: TrafficPoller?
var nextPoll = Date.distantPast
var nextCheck = Date.distantPast
var failover = Failover()
var automatic = AutoMonitor()
var previous: Gateway?
var lastAccepted: UUID?
var sleepAssertion: Process?
service.onStart = {
  poller = TrafficPoller(root: store.root, engine: Control.engine)
  nextPoll = Date().addingTimeInterval(3)
}
service.beforeStop = {
  try? poller?.poll()
  poller = nil
}

func updatePower(_ gateway: Gateway) {
  if sleepAssertion?.isRunning == true { sleepAssertion?.terminate() }
  sleepAssertion = nil
  guard gateway.preventSleep else { return }
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
  // Only on AC power, and release automatically if the supervisor dies.
  task.arguments = ["-s", "-w", String(getpid())]
  do {
    try task.run()
    sleepAssertion = task
  } catch {
    store.log("Cannot prevent idle sleep")
  }
}

func tick() {
  service.step()
  mobile.tick(service)
  guard let gateway = service.gateway else { return }
  if gateway != previous || store.state?.accepted != lastAccepted {
    lastAccepted = store.state?.accepted
    previous = gateway
    failover = Failover()
    automatic = AutoMonitor()
    nextCheck = .distantPast
    updatePower(gateway)
  }
  if Date() >= nextPoll {
    try? poller?.poll()
    nextPoll = Date().addingTimeInterval(3)
  }
  if gateway.automatic != nil {
    automatic.tick(gateway, service: service, engine: Control.engine)
  } else if Date() >= nextCheck {
    if let next = failover.tick(gateway), !service.replace(with: next) {
      failover = Failover()
    }
    nextCheck = Date().addingTimeInterval(5)
  }
}

repeat {
  autoreleasepool { tick() }
} while termination.wait(timeout: .now() + .milliseconds(500)) == .timedOut
service.shutdown()
if sleepAssertion?.isRunning == true { sleepAssertion?.terminate() }
close(lock)
