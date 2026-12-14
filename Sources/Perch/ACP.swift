// Perch speaks the Agent Client Protocol (ACP) to the coding agents on this Mac. Every app that runs agents
// (T3 Code, Orca, Zed, a plain terminal) runs the same few command line agents, and those agents keep their
// sessions themselves. So Perch talks to the agent, not to the app: it can find the session that wrote a branch,
// whichever app started it, and hand that session a review. ACP is JSON-RPC, one message a line, over the
// agent's standard input and output. https://agentclientprotocol.com
import Foundation

/// A coding agent Perch can talk to. Claude Code and Codex speak ACP through a small adapter Perch installs
/// for itself; the others speak it natively.
enum AgentKind: String, Codable, CaseIterable, Identifiable {
  case claude, codex, gemini, copilot, opencode

  var id: String { rawValue }
  var title: String {
    switch self {
    case .claude: return "Claude Code"
    case .codex: return "Codex"
    case .gemini: return "Gemini"
    case .copilot: return "Copilot"
    case .opencode: return "OpenCode"
    }
  }
  /// The command line tool whose presence says this Mac uses the agent.
  var tool: String { self == .claude ? "claude" : rawValue }
  /// The adapter package, pinned, for an agent that does not speak ACP itself.
  var adapter: (package: String, version: String, bin: String)? {
    switch self {
    case .claude: return ("@agentclientprotocol/claude-agent-acp", "0.115.0", "claude-agent-acp")
    case .codex: return ("@agentclientprotocol/codex-acp", "2.13.0", "codex-acp")
    default: return nil
    }
  }
  /// How the agent starts in ACP mode when it speaks it natively.
  var native: [String] {
    switch self {
    case .gemini: return ["--acp"]
    case .copilot: return ["--acp", "--stdio"]
    case .opencode: return ["acp"]
    default: return []
    }
  }

  var installed: Bool { Tools.has(Tools.find(tool)) }
  /// Whether Perch talks to this agent at all: looks for its sessions, sends it reviews and conflicts. Copilot is
  /// off until you turn it on under Settings, Connections. The others are on.
  var enabled: Bool { UserDefaults.standard.object(forKey: "agentOn." + rawValue) as? Bool ?? (self != .copilot) }
  func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: "agentOn." + rawValue) }
  /// The agents this Mac has and Perch may use, in the order above.
  static var onMac: [AgentKind] { allCases.filter { $0.installed && $0.enabled } }

  /// Reads an agent's name back from a commit trailer, a bot login or an app's provider name.
  static func named(_ s: String) -> AgentKind? {
    let l = s.lowercased()
    if l.contains("claude") || l.contains("anthropic") { return .claude }
    if l.contains("codex") || l.contains("openai") || l.contains("chatgpt") { return .codex }
    if l.contains("gemini") || l.contains("google") { return .gemini }
    if l.contains("copilot") { return .copilot }
    if l.contains("opencode") { return .opencode }
    return nil
  }
}

/// The adapters Perch keeps in its own folder, so nothing is installed on the Mac at large.
enum Adapters {
  static let dir = Config.supportDir.appendingPathComponent("acp")
  static func path(_ k: AgentKind) -> String? { k.adapter.map { dir.appendingPathComponent("node_modules/.bin/\($0.bin)").path } }
  static func ready(_ k: AgentKind) -> Bool { k.adapter == nil || path(k).map(FileManager.default.isExecutableFile) == true && installedVersion(k) == k.adapter?.version }
  static var npm: String? { let n = Tools.find("npm"); return Tools.has(n) ? n : nil }

  private static func installedVersion(_ k: AgentKind) -> String? {
    guard let a = k.adapter, let d = try? Data(contentsOf: dir.appendingPathComponent("node_modules/\(a.package)/package.json")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return j["version"] as? String
  }

  /// Installs the adapter at its pinned version. Needs npm, which comes with Node.
  static func install(_ k: AgentKind) async -> Bool {
    guard let a = k.adapter else { return true }
    if ready(k) { return true }
    guard let npm else { return false }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let pkg = dir.appendingPathComponent("package.json")
    if !FileManager.default.fileExists(atPath: pkg.path) { try? #"{"name":"perch-acp","private":true}"#.write(to: pkg, atomically: true, encoding: .utf8) }
    let r = await run(npm, ["install", "--no-fund", "--no-audit", "--save-exact", "\(a.package)@\(a.version)"], timeout: 300, mergeErr: true, cwd: dir.path)
    return r.ok && ready(k)
  }

  /// The program and arguments that start the agent in ACP mode, or nil when it cannot start.
  static func launch(_ k: AgentKind) -> (String, [String])? {
    if k.adapter != nil { return ready(k) ? path(k).map { ($0, []) } : nil }
    let t = Tools.find(k.tool)
    return Tools.has(t) ? (t, k.native) : nil
  }
}

/// One session an agent keeps, as the agent lists it.
struct AgentSession: Identifiable, Equatable, Codable, Hashable {
  let kind: AgentKind
  let id: String
  let cwd: String
  let title: String
  let updated: Date
  /// Written to in the last minute and a half: another app may be driving it right now.
  var live: Bool { Date().timeIntervalSince(updated) < 90 }
}

/// One running agent, talked to over ACP. Requests wait for their answer; notifications and the agent's own
/// requests (permission asks) go to the handlers.
final class ACPConn: @unchecked Sendable {
  let kind: AgentKind
  private let p = Process()
  private let input = Pipe(), output = Pipe()
  private let lock = NSLock()
  private var next = 1
  private typealias Reply = CheckedContinuation<[String: Any]?, Never>
  private var waiting: [Int: Reply]? = [:]
  private let writeLock = NSLock()
  private var buffer = Data()
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  private(set) var info: [String: Any] = [:]

  /// A `session/update` notification's `params`.
  private var updateHandler: (@Sendable ([String: Any]) -> Void)?
  var onUpdate: (@Sendable ([String: Any]) -> Void)? {
    get { locked { updateHandler } }
    set { locked { updateHandler = newValue } }
  }
  /// A `session/request_permission` request's `params`. Returns the chosen option's id, or nil to cancel.
  private var askHandler: (@Sendable ([String: Any]) async -> String?)?
  var onAsk: (@Sendable ([String: Any]) async -> String?)? {
    get { locked { askHandler } }
    set { locked { askHandler = newValue } }
  }

  init(kind: AgentKind, path: String, args: [String], cwd: String?) {
    self.kind = kind
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.currentDirectoryURL = URL(fileURLWithPath: cwd ?? NSHomeDirectory())
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin:" + (Shell.env?["PATH"] ?? "")
    // Perch may itself run inside an agent's terminal; the agent it starts must not think it is nested.
    for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CODEX_SANDBOX"] { env.removeValue(forKey: k) }
    p.environment = env
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
  }

  /// Starts the agent and says hello. Installs its adapter first when it needs one.
  static func open(_ kind: AgentKind, cwd: String? = nil) async -> ACPConn? {
    guard await Adapters.install(kind), let (path, args) = Adapters.launch(kind) else { return nil }
    let c = ACPConn(kind: kind, path: path, args: args, cwd: cwd)
    guard c.begin() else { return nil }
    let hello = await c.call("initialize", ["protocolVersion": 1,
                                            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                                            "clientInfo": ["name": "perch", "title": "Perch", "version": (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")]], timeout: 90)
    guard let result = hello?["result"] as? [String: Any] else { c.close(); return nil }
    c.info = result
    return c
  }

  private func begin() -> Bool {
    output.fileHandleForReading.readabilityHandler = { [weak self] h in
      let d = h.availableData
      guard let self else { return }
      if d.isEmpty { h.readabilityHandler = nil; self.ended(); return }
      self.take(d)
    }
    p.terminationHandler = { [weak self] _ in self?.ended() }
    do { try p.run() } catch { return false }
    return true
  }

  private func ended() {
    let pending = locked { defer { waiting = nil }; return waiting }
    guard let pending else { return }
    for reply in pending.values { reply.resume(returning: nil) }
  }

  private func take(_ d: Data) {
    lock.lock()
    buffer.append(d)
    var lines: [Data] = []
    while let nl = buffer.firstIndex(of: 0x0A) {
      lines.append(buffer.subdata(in: buffer.startIndex..<nl))
      buffer.removeSubrange(buffer.startIndex...nl)
    }
    lock.unlock()
    for l in lines {
      guard let m = try? JSONSerialization.jsonObject(with: l) as? [String: Any] else { continue }
      handle(m)
    }
  }

  private func handle(_ m: [String: Any]) {
    let method = m["method"] as? String
    if let method {
      let params = m["params"] as? [String: Any] ?? [:]
      if let id = m["id"] {
        // The agent asks Perch something. Perch answers permission asks and nothing else: it offered no files
        // and no terminal, so the agent does those itself.
        if method == "session/request_permission", let ask = onAsk {
          Task {
            let pick = await ask(params)
            self.send(["jsonrpc": "2.0", "id": id, "result": ["outcome": pick.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]]])
          }
        } else {
          send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Perch does not offer \(method)"]])
        }
      } else if method == "session/update" {
        onUpdate?(params)
      }
      return
    }
    guard let id = (m["id"] as? NSNumber)?.intValue else { return }
    locked { waiting?.removeValue(forKey: id) }?.resume(returning: m)
  }

  @discardableResult private func send(_ m: [String: Any]) -> Bool {
    guard JSONSerialization.isValidJSONObject(m), var d = try? JSONSerialization.data(withJSONObject: m) else { return false }
    d.append(0x0A)
    writeLock.lock()
    defer { writeLock.unlock() }
    guard p.isRunning, locked({ waiting != nil }) else { return false }
    do { try input.fileHandleForWriting.write(contentsOf: d); return true } catch { return false }
  }

  /// Sends a request and waits for its answer: the whole message, with `result` or `error`. Nil when the agent
  /// quit or did not answer in time.
  func call(_ method: String, _ params: [String: Any], timeout: TimeInterval = 120) async -> [String: Any]? {
    return await withCheckedContinuation { (c: CheckedContinuation<[String: Any]?, Never>) in
      let request = locked { () -> Int? in
        guard waiting != nil else { return nil }
        defer { next += 1 }
        waiting?[next] = c
        return next
      }
      guard let id = request else { c.resume(returning: nil); return }
      guard send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else {
        locked { waiting?.removeValue(forKey: id) }?.resume(returning: nil)
        return
      }
      if timeout > 0 {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
          guard let self else { return }
          let late = self.locked { self.waiting?.removeValue(forKey: id) }
          late?.resume(returning: nil)
        }
      }
    }
  }

  func notify(_ method: String, _ params: [String: Any]) { send(["jsonrpc": "2.0", "method": method, "params": params]) }

  func close() {
    ended()
    output.fileHandleForReading.readabilityHandler = nil
    if p.isRunning { p.terminate() }
  }

  private var caps: [String: Any] { info["agentCapabilities"] as? [String: Any] ?? [:] }
  private var sessionCaps: [String: Any] { caps["sessionCapabilities"] as? [String: Any] ?? [:] }
  var canList: Bool { sessionCaps["list"] != nil }
  var canResume: Bool { sessionCaps["resume"] != nil }
  var canLoad: Bool { caps["loadSession"] as? Bool == true }

  /// The sessions the agent kept for a folder, newest first.
  func sessions(cwd: String, pages: Int = 2) async -> [AgentSession] {
    guard canList else { return [] }
    var out: [AgentSession] = [], cursor: Any = NSNull()
    for _ in 0..<pages {
      var params: [String: Any] = ["cwd": cwd]
      if !(cursor is NSNull) { params["cursor"] = cursor }
      guard let r = await call("session/list", params, timeout: 30)?["result"] as? [String: Any] else { break }
      for s in r["sessions"] as? [[String: Any]] ?? [] {
        guard let id = s["sessionId"] as? String else { continue }
        let at = (s["updatedAt"] as? String).flatMap(ACPConn.date) ?? .distantPast
        out.append(AgentSession(kind: kind, id: id, cwd: s["cwd"] as? String ?? cwd, title: s["title"] as? String ?? "", updated: at))
      }
      guard let n = r["nextCursor"], !(n is NSNull) else { break }
      cursor = n
    }
    return out.sorted { $0.updated > $1.updated }
  }

  /// Picks a session up again, in its folder, with Perch's tools attached. Resume when the agent can (no history
  /// sent back), load otherwise.
  func reopen(_ s: AgentSession, mcp: [[String: Any]]) async -> Bool {
    let params: [String: Any] = ["sessionId": s.id, "cwd": s.cwd, "mcpServers": mcp]
    if canResume, (await call("session/resume", params, timeout: 120))?["result"] != nil { return true }
    if canLoad, (await call("session/load", params, timeout: 180))?["result"] != nil { return true }
    return false
  }

  /// Starts a new session in a folder. Returns its id.
  func newSession(cwd: String, mcp: [[String: Any]]) async -> String? {
    let r = await call("session/new", ["cwd": cwd, "mcpServers": mcp], timeout: 120)
    return (r?["result"] as? [String: Any])?["sessionId"] as? String
  }

  /// One turn: sends the prompt and waits until the agent stops. Returns why it stopped ("end_turn",
  /// "cancelled", ...), or nil when it quit.
  func prompt(_ sessionId: String, _ text: String) async -> String? {
    let r = await call("session/prompt", ["sessionId": sessionId, "prompt": [["type": "text", "text": text]]], timeout: 0)
    if let res = r?["result"] as? [String: Any] { return res["stopReason"] as? String ?? "end_turn" }
    return r?["error"] != nil ? "error" : nil
  }

  func cancel(_ sessionId: String) { notify("session/cancel", ["sessionId": sessionId]) }

  private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
  private static let isoPlain = ISO8601DateFormatter()
  static func date(_ s: String) -> Date? { iso.date(from: s) ?? isoPlain.date(from: s) }
}

/// Perch's own tools, handed to every session Perch starts or picks up, so the agent can ask Perch whether its
/// change is ready before it says it is done. See [[PerchMCP]].
enum PerchTools {
  static var servers: [[String: Any]] {
    guard let me = Bundle.main.executablePath else { return [] }
    return [["name": "perch", "command": me, "args": ["--mcp"], "env": [] as [Any]]]
  }
}

/// Adds Perch's check to each agent's own tool list, through the agent's own `mcp add`, so sessions started in any
/// app have it too. Perch already hands it to the sessions it starts itself.
enum PerchToolsInstall {
  static func command(_ k: AgentKind, me: String) -> (String, [String])? {
    let t = Tools.find(k.tool)
    guard Tools.has(t) else { return nil }
    switch k {
    case .claude: return (t, ["mcp", "add", "--scope", "user", "perch", "--", me, "--mcp"])
    case .codex: return (t, ["mcp", "add", "perch", "--", me, "--mcp"])
    case .gemini: return (t, ["mcp", "add", "--scope", "user", "perch", me, "--", "--mcp"])  // its own order: the path first
    default: return nil
    }
  }
  /// Takes it out again. Claude Code finds it in whichever scope it was added to.
  static func removal(_ k: AgentKind) -> (String, [String])? {
    let t = Tools.find(k.tool)
    guard Tools.has(t) else { return nil }
    switch k {
    case .claude: return (t, ["mcp", "remove", "perch"])
    case .codex: return (t, ["mcp", "remove", "perch"])
    case .gemini: return (t, ["mcp", "remove", "--scope", "user", "perch"])
    default: return nil
    }
  }
  static var supported: [AgentKind] { AgentKind.onMac.filter { [.claude, .codex, .gemini].contains($0) } }

  /// Whether the agent lists a server named exactly perch, or nil when its list could not be read.
  static func has(_ k: AgentKind) async -> Bool? {
    let t = Tools.find(k.tool)
    guard Tools.has(t) else { return false }
    let r = await run(t, ["mcp", "list"], timeout: 30, mergeErr: true)
    guard r.ok else { return nil }
    // Each agent prints a server as its name first: "perch: ...", "perch   /path", or "○ perch: ...".
    return r.out.split(separator: "\n").contains { line in
      let first = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first { !["○", "●", "✓", "✗", "-"].contains(String($0)) }
      return first.map { $0.hasSuffix(":") ? String($0.dropLast()) : String($0) } == "perch"
    }
  }

  /// Adds it to every agent that does not have it yet. Returns the names it was added to.
  static func addAll() async -> [String] {
    guard let me = Bundle.main.executablePath else { return [] }
    var done: [String] = []
    for k in supported {
      if await has(k) == true { done.append(k.title); continue }
      guard let (path, args) = command(k, me: me) else { continue }
      if await run(path, args, timeout: 60, mergeErr: true).ok { done.append(k.title) }
    }
    return done
  }
}
