// Local runs: the folders the user added, what is listening from each of them right now, and one
// button to start or stop it. Worktrees of the same repository show up by themselves.
import AppKit
import SwiftUI

/// One way to start a project: a name for the button and the command behind it.
/// "{branch}" in the command is replaced by the branch picked at run time.
struct RunOption: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var name: String
  var command: String
  var asksBranch: Bool { command.contains("{branch}") }
}

/// A folder the user wants to run, and the ways to start it.
struct Project: Codable, Identifiable, Equatable {
  var id: String
  var name: String
  var folder: String
  var runs: [RunOption]
  var command: String { runs.first?.command ?? "" }

  init(id: String = UUID().uuidString, name: String, folder: String, command: String = "", runs: [RunOption]? = nil) {
    self.id = id; self.name = name; self.folder = folder
    self.runs = runs ?? (command.isEmpty ? [] : [RunOption(name: "Run", command: command)])
  }
  private enum Keys: String, CodingKey { case id, name, folder, runs, command }
  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: Keys.self)
    id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
    name = try c.decode(String.self, forKey: .name)
    folder = try c.decode(String.self, forKey: .folder)
    // Saved by an older version: one command, no name.
    let old = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
    runs = try c.decodeIfPresent([RunOption].self, forKey: .runs) ?? (old.isEmpty ? [] : [RunOption(name: "Run", command: old)])
  }
  func encode(to e: Encoder) throws {
    var c = e.container(keyedBy: Keys.self)
    try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(folder, forKey: .folder); try c.encode(runs, forKey: .runs)
  }
}

enum Projects {
  static func load() -> [Project] {
    guard let d = UserDefaults.standard.data(forKey: "projects"),
          let list = try? JSONDecoder().decode([Project].self, from: d) else { return [] }
    return list
  }
  static func save(_ list: [Project]) {
    UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "projects")
  }

  /// A fair first guess at how a folder starts, from what is in it. The user can change it.
  static func guessCommand(_ folder: String) -> String {
    let fm = FileManager.default
    func has(_ f: String) -> Bool { fm.fileExists(atPath: folder + "/" + f) }
    if has("package.json"), let d = fm.contents(atPath: folder + "/package.json"),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let scripts = j["scripts"] as? [String: Any] {
      let script = scripts["dev"] != nil ? "dev" : (scripts["start"] != nil ? "start" : "")
      guard !script.isEmpty else { return "" }
      if has("pnpm-lock.yaml") { return "pnpm \(script)" }
      if has("yarn.lock") { return "yarn \(script)" }
      if has("bun.lockb") || has("bun.lock") { return "bun run \(script)" }
      return "npm run \(script)"
    }
    if has("Cargo.toml") { return "cargo run" }
    if has("manage.py") { return "python manage.py runserver" }
    if has("go.mod") { return "go run ." }
    return ""
  }
}

/// Something running from a checkout: the project's own folder, one of its worktrees, another clone of
/// the same repository, or a folder that is in no project at all.
struct Server: Identifiable, Equatable {
  let root: String
  let branch: String
  let ports: [Int]
  let pids: [Int32]
  var windows: [Int32] = []  // desktop windows (Electron) open from this checkout
  var id: String { root }
  var port: Int? { ports.first }
  var folder: String { (root as NSString).lastPathComponent }
  var name: String { branch.isEmpty ? folder : branch }
}

/// A run that was started and is not up yet.
struct Job: Equatable {
  enum Outcome { case waiting, up, failed }
  enum Phase: Equatable { case running, exited(Int32, Date) }
  let id = UUID()
  let option: String
  let name: String
  let since: Date
  var stage = ""
  var expect: Double?        // how long this took last time
  var before: Set<Int32>     // what was already listening when it started
  private(set) var phase = Phase.running

  mutating func exited(_ run: UUID, code: Int32, at time: Date) -> Bool {
    guard run == id, phase == .running else { return false }
    phase = .exited(code, time)
    return true
  }

  func outcome(listeners: Set<Int32>, at time: Date) -> Outcome {
    if !listeners.isSubset(of: before) { return .up }
    guard case .exited(let code, let exitTime) = phase else { return .waiting }
    if code != 0 { return .failed }
    return time.timeIntervalSince(exitTime) > 6 ? .up : .waiting
  }
}

/// What a login shell sees (a PATH with node, pnpm, docker and the rest). Loaded lazily off the main thread
/// so startup and tool discovery never block on a `/bin/zsh -lc` fork.
enum Shell {
  private static let envLock = NSLock()
  nonisolated(unsafe) private static var _env: [String: String]?
  nonisolated(unsafe) private static var _envLoaded = false

  /// Already-loaded login shell environment, if available, without blocking.
  static var cachedEnv: [String: String]? {
    envLock.lock(); defer { envLock.unlock() }
    return _env
  }

  /// Warms the login shell environment asynchronously off the main thread.
  static func warmEnv() {
    envLock.lock()
    let needed = !_envLoaded
    envLock.unlock()
    guard needed else { return }
    DispatchQueue.global(qos: .utility).async { _ = env }
  }

  static var env: [String: String]? {
    envLock.lock()
    if _envLoaded {
      let cached = _env
      envLock.unlock()
      return cached
    }
    envLock.unlock()
    let loaded = probeLoginEnv()
    envLock.lock()
    if !_envLoaded { _env = loaded; _envLoaded = true }
    let result = _env
    envLock.unlock()
    return result
  }

  private static func probeLoginEnv() -> [String: String]? {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", "/usr/bin/env -0"]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    var out: [String: String] = [:]
    for pair in String(decoding: data, as: UTF8.self).split(separator: "\0") {
      guard let eq = pair.firstIndex(of: "=") else { continue }
      out[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
    }
    return out["PATH"] == nil ? nil : out
  }

  static let logs: URL = {
    let u = Config.supportDir.appendingPathComponent("logs")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  /// Starts a command in a folder. It keeps running when the app quits: the app only watches it, to know
  /// when the command itself has ended. `done` gets the exit code.
  static func start(_ command: String, in folder: String, log: URL, done: @escaping @Sendable (Int32) -> Void) -> Process? {
    FileManager.default.createFile(atPath: log.path, contents: nil)
    guard let out = try? FileHandle(forWritingTo: log) else { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    let e = cachedEnv
    // Ignoring the hang-up signal is what lets a server outlive the app that started it.
    p.arguments = [e == nil ? "-lc" : "-c", "trap '' HUP; \(command)"]
    if let e { p.environment = e } else { warmEnv() }
    p.currentDirectoryURL = URL(fileURLWithPath: folder)
    p.standardOutput = out
    p.standardError = out
    p.standardInput = FileHandle.nullDevice
    p.terminationHandler = { done($0.terminationStatus) }
    do { try p.run() } catch { return nil }
    return p
  }
}

@MainActor
final class RunStore: ObservableObject {
  @Published var projects: [Project] = Projects.load()
  @Published var servers: [String: [Server]] = [:]   // project id to what runs: its own folder first
  @Published var others: [Server] = []               // dev servers that belong to no project
  @Published var jobs: [String: Job] = [:]           // project id to the run that is coming up
  @Published var failed: Set<String> = []            // project ids whose last start brought nothing up
  @Published var stopping: Set<String> = []          // checkout roots being stopped
  @Published var branches: [String: [String]] = [:]  // project id to the branches of its remote, newest first
  private var procs: [String: Process] = [:]
  private var timer: Timer?
  private var jobTimer: Timer?
  private var reading = false

  /// Reads what is running periodically while the window can be seen, and not at all while it cannot.
  func setVisible(_ visible: Bool) {
    timer?.invalidate()
    timer = nil
    guard visible, !demo else { return }
    // Defer the initial kernel process scan past the first painted frame.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    t.tolerance = 1.0
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func settingsChanged() {
    projects = Projects.load()
    let active = Set(projects.map(\.id))
    for id in jobs.keys where !active.contains(id) { forgetJob(id) }
    failed.formIntersection(active)
    refresh()
  }
  func refresh() { Task { await read() } }

  func read() async {
    if reading || demo { return }
    reading = true
    defer { reading = false }
    let list = projects
    let found = await Task.detached(priority: .utility) { RunStore.find(list) }.value
    guard projects == list else { refresh(); return }
    if found.mine != servers { servers = found.mine }
    if found.others != others { others = found.others }
    let live = Set(found.mine.values.flatMap { $0.map(\.root) }).union(found.others.map(\.root))
    stopping.formIntersection(live)
    for p in list { watch(p) }
  }

  /// Looks at a run that is coming up: its step, and whether it is up, or has failed.
  private func watch(_ p: Project) {
    guard var job = jobs[p.id] else { return }
    job.stage = stage(in: log(p)) ?? job.stage
    let now = Set((servers[p.id] ?? []).flatMap(\.pids))
    let elapsed = Date().timeIntervalSince(job.since)
    // Up: something new listens. A command that ended well with nothing new (a window, or "already running") is up too.
    switch job.outcome(listeners: now, at: Date()) {
    case .up:
      var times = UserDefaults.standard.dictionary(forKey: "runTimes") as? [String: Double] ?? [:]
      times[job.option] = elapsed
      UserDefaults.standard.set(times, forKey: "runTimes")
      forgetJob(p.id)
      Feel.play(.serverUp)
    case .failed:
      forgetJob(p.id); failed.insert(p.id)
      Feel.play(.serverFailed)
    case .waiting:
      if jobs[p.id] != job { jobs[p.id] = job }
    }
  }

  private func forgetJob(_ id: String) {
    procs[id] = nil; jobs[id] = nil
    if jobs.isEmpty { jobTimer?.invalidate(); jobTimer = nil }
  }

  /// The last step a running command named. A command names a step by printing a line that starts with "STAGE ".
  private func stage(in log: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: log) else { return nil }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: size > 6000 ? size - 6000 : 0)
    let tail = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    return tail.split(separator: "\n").last { $0.hasPrefix("STAGE ") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
  }

  /// Sorts every listener on the Mac into the checkout it runs from. A listener belongs to the deepest
  /// checkout that holds it. A clone of a project's repository somewhere else on the disk counts as that
  /// project's. Whatever is left and runs from a folder of the user's is a dev server of no project.
  nonisolated static func find(_ projects: [Project]) -> (mine: [String: [Server]], others: [Server]) {
    let scan = Scan.listenersAndNamed("Electron")
    let all = scan.listeners
    let wins = scan.named
    var roots: [(project: String, root: String)] = []
    var origins: [String: String] = [:]
    for p in projects {
      roots.append((p.id, p.folder))
      for w in Scan.worktrees(of: p.folder) { roots.append((p.id, w)) }
      let o = Scan.origin(of: p.folder)
      if !o.isEmpty, origins[o] == nil { origins[o] = p.id }
    }
    let home = NSHomeDirectory()
    var held: [String: [Listener]] = [:]
    var owner: [String: String] = [:]
    var loose: [String: [Listener]] = [:]
    for l in all {
      if let h = roots.filter({ l.cwd == $0.root || l.cwd.hasPrefix($0.root + "/") }).max(by: { $0.root.count < $1.root.count }) {
        held[h.root, default: []].append(l); owner[h.root] = h.project
        continue
      }
      // Not under a project's folder. Only folders of the user's own count: apps and system services run from "/".
      guard l.cwd.hasPrefix(home + "/"), !l.cwd.hasPrefix(home + "/Library/"), !l.cwd.hasPrefix(home + "/.Trash") else { continue }
      let root = Scan.gitRoot(of: l.cwd) ?? l.cwd
      if let project = origins[Scan.origin(of: root)] { held[root, default: []].append(l); owner[root] = project }
      else { loose[root, default: []].append(l) }
    }
    func server(_ root: String, _ ls: [Listener]) -> Server {
      Server(root: root, branch: Scan.branch(of: root), ports: Array(Set(ls.flatMap(\.ports))).sorted(), pids: ls.map(\.pid).sorted(),
             windows: wins.filter { $0.cwd == root || $0.cwd.hasPrefix(root + "/") }.map(\.pid))
    }
    var mine: [String: [Server]] = [:]
    for p in projects {
      // The project's own folder first, then the rest by name.
      let its = held.filter { owner[$0.key] == p.id }.map { server($0.key, $0.value) }
      mine[p.id] = its.sorted { ($0.root != p.folder ? 1 : 0, $0.name) < ($1.root != p.folder ? 1 : 0, $1.name) }
    }
    return (mine.filter { !$0.value.isEmpty }, loose.map { server($0.key, $0.value) }.sorted { $0.name < $1.name })
  }

  func own(_ p: Project) -> Server? { servers[p.id]?.first { $0.root == p.folder } }
  func log(_ p: Project) -> URL { Shell.logs.appendingPathComponent(p.name.replacingOccurrences(of: "/", with: "-") + ".log") }

  /// The branch a run uses when its command asks for one: the last one picked, or the repository's main one.
  func branch(of p: Project) -> String {
    if let b = (UserDefaults.standard.dictionary(forKey: "runBranch") as? [String: String])?[p.id], !b.isEmpty { return b }
    let head = (try? String(contentsOfFile: Scan.gitDir(of: p.folder, common: true) + "/refs/remotes/origin/HEAD", encoding: .utf8)) ?? ""
    return head.hasPrefix("ref: refs/remotes/origin/") ? head.dropFirst(25).trimmingCharacters(in: .whitespacesAndNewlines) : "main"
  }
  func setBranch(_ b: String, of p: Project) {
    var all = UserDefaults.standard.dictionary(forKey: "runBranch") as? [String: String] ?? [:]
    all[p.id] = b
    UserDefaults.standard.set(all, forKey: "runBranch")
    objectWillChange.send()
  }
  /// Reads the remote's branches from what the checkout already knows, newest first. No network.
  func loadBranches(_ p: Project) {
    Task {
      let r = await Perch.run("/usr/bin/git", ["-C", p.folder, "for-each-ref", "--sort=-committerdate", "--format=%(refname:lstrip=3)", "refs/remotes/origin"], timeout: 10)
      var list = r.out.split(separator: "\n").map(String.init).filter { $0 != "HEAD" && !$0.isEmpty }
      let main = branch(of: p)
      list.removeAll { $0 == main }
      branches[p.id] = [main] + list.prefix(40)
    }
  }

  func run(_ p: Project, _ option: RunOption? = nil) {
    guard let o = option ?? p.runs.first, !o.command.isEmpty, jobs[p.id] == nil else { return }
    failed.remove(p.id)
    let command = o.command.replacingOccurrences(of: "{branch}", with: branch(of: p))
    let id = p.id
    let last = (UserDefaults.standard.dictionary(forKey: "runTimes") as? [String: Double])?[o.id]
    let job = Job(option: o.id, name: o.name, since: Date(), expect: last, before: Set((servers[id] ?? []).flatMap(\.pids)))
    guard let proc = Shell.start(command, in: p.folder, log: log(p), done: { [weak self, runID = job.id] code in
      Task { @MainActor in
        guard let self, var current = self.jobs[id], current.exited(runID, code: code, at: Date()) else { return }
        self.jobs[id] = current
        self.refresh()
      }
    }) else { failed.insert(p.id); Feel.play(.serverFailed); return }
    Feel.play(.tap)
    procs[p.id] = proc
    jobs[id] = job
    // While something is coming up, look every second, seen or not, so the row turns green as soon as it is up.
    if jobTimer == nil {
      let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
      RunLoop.main.add(t, forMode: .common)
      jobTimer = t
    }
  }

  /// Gives up on a run that is still coming up.
  func cancel(_ p: Project) {
    if let process = procs[p.id], process.isRunning { process.terminate() }
    forgetJob(p.id)
  }

  func open(_ s: Server) { if let port = s.port { openLink("http://localhost:\(port)") } }
  func openLog(_ p: Project) { NSWorkspace.shared.open(log(p)) }

  /// Stops what listens from a checkout, the dev runners that started it, so a file watcher cannot bring
  /// the server back, and its desktop windows. A terminal, an editor or an agent working in the folder stays.
  func stop(_ s: Server, of p: Project? = nil) {
    stopping.insert(s.root)
    Feel.play(.serverStopped)
    if let p { cancel(p) }
    let root = s.root, pids = s.pids, windows = s.windows
    Task.detached(priority: .userInitiated) {
      var kill = Set(pids).union(windows)
      for pid in pids {
        var up = pid
        while let parent = Scan.parent(up), parent.pid > 1, !kill.contains(parent.pid) {
          let dir = Scan.cwd(parent.pid) ?? ""
          guard dir == root || dir.hasPrefix(root + "/"), RunStore.isRunner(Scan.command(parent.pid)),
                Scan.parent(parent.pid)?.leadsSession == false else { break }
          kill.insert(parent.pid)
          up = parent.pid
        }
      }
      for pid in kill { Darwin.kill(pid, SIGTERM) }
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      // Anything that ignored the polite ask.
      for pid in kill where Darwin.kill(pid, 0) == 0 { Darwin.kill(pid, SIGKILL) }
      await self.read()
    }
  }

  /// True for a dev runner: a package manager or a script runner that was asked to serve or watch.
  nonisolated static func isRunner(_ argv: [String]) -> Bool {
    guard let first = argv.first else { return false }
    let tools: Set<String> = ["node", "pnpm", "npm", "yarn", "bun", "deno", "turbo", "tsx", "sh", "bash", "zsh", "nohup", "python", "python3", "uv", "cargo", "go", "make"]
    guard tools.contains((first as NSString).lastPathComponent) else { return false }
    let rest = argv.dropFirst().joined(separator: " ")
    let words = ["dev", "start", "serve", "watch", "turbo", "tsx", "vite", "next", "nodemon", "runserver", "run", "nohup"]
    return words.contains { rest.range(of: "(^|[ /:.-])\($0)([ :.]|$)", options: .regularExpression) != nil }
  }
}
