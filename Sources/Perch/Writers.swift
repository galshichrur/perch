// Who wrote each pull request, and the way back to them. Perch looks in the folders on this Mac that have the
// pull request's branch checked out and asks every agent it can talk to (over ACP, see [[ACPConn]]) which of its
// sessions worked there. That finds the writer whichever app ran it: T3 Code, Orca, a terminal. A review then goes
// back to that same session, with its whole context, and Perch shows the agent working on it.
import AppKit
import SwiftUI

@MainActor
final class Writers: ObservableObject {
  static let shared = Writers()

  /// The newest session that worked on each pull request, by the pull request's id.
  @Published private(set) var byPR: [Int: AgentSession] = [:]
  @Published private(set) var scanning = false
  /// Sessions Perch started itself, by "repo|branch". They win over anything found.
  private var own: [String: AgentSession] = [:]
  /// Writers found before, by "repo|branch": a branch no longer checked out keeps the writer it had.
  private var seen: [String: AgentSession] = [:]
  private var last = Date.distantPast
  private let ownURL = Config.supportDir.appendingPathComponent("writers-v1.json")
  private let seenURL = Config.supportDir.appendingPathComponent("writers-seen-v1.json")

  private init() {
    if demo {
      let now = Date()
      for (id, k, t) in [(412, AgentKind.claude, "Offline mode"), (415, .codex, "Retry the upload"), (423, .claude, "Search as you type"), (398, .gemini, "Passkeys")] {
        byPR[id] = AgentSession(kind: k, id: "demo-\(id)", cwd: "/demo/atlas-wt/\(id)", title: t, updated: now.addingTimeInterval(-3600))
      }
      return
    }
    if let d = try? Data(contentsOf: ownURL), let o = try? JSONDecoder().decode([String: AgentSession].self, from: d) { own = o }
    if let d = try? Data(contentsOf: seenURL), let o = try? JSONDecoder().decode([String: AgentSession].self, from: d) { seen = o }
  }

  /// Forgets the writers of an agent that was turned off, so nothing is sent to it.
  func drop(_ kind: AgentKind) { byPR = byPR.filter { $0.value.kind != kind } }

  /// Remembers a session Perch started for a branch, so its pull request finds it later.
  func started(_ s: AgentSession, repo: String, branch: String) {
    own["\(repo.lowercased())|\(branch)"] = s
    if let d = try? JSONEncoder().encode(own) { try? d.write(to: ownURL) }
  }

  /// Looks again, at most every five minutes unless forced. Only your own open pull requests with a branch
  /// checked out on this Mac are looked at: a review goes back to whoever wrote your change.
  func scan(_ prs: [PR], force: Bool = false) {
    guard !scanning, force || Date().timeIntervalSince(last) > 300 else { return }
    let mine = prs.filter { $0.ask == nil && !$0.head.isEmpty && !$0.repo.isEmpty }
    guard !mine.isEmpty else { return }
    let kinds = AgentKind.onMac.filter { $0.adapter == nil || Adapters.npm != nil }
    guard !kinds.isEmpty else { return }
    scanning = true
    last = Date()
    let owned = own, before = seen
    // Pre-index [branch: [folders]] once per repo instead of scanning worktrees per PR.
    var places: [(id: Int, repo: String, head: String, folders: [String], main: String)] = []
    var repoIndex: [String: (main: String, byBranch: [String: [String]])] = [:]
    for pr in mine {
      let entry: (main: String, byBranch: [String: [String]])
      if let cached = repoIndex[pr.repo] {
        entry = cached
      } else {
        let main = Config.localRepo(pr.repo)
        var map: [String: [String]] = [:]
        if !main.isEmpty {
          for f in [main] + Scan.worktrees(of: main) {
            let br = Scan.branch(of: f)
            if !br.isEmpty { map[br, default: []].append(f) }
          }
        }
        entry = (main, map)
        repoIndex[pr.repo] = entry
      }
      guard !entry.main.isEmpty else { continue }
      places.append((pr.id, pr.repo, pr.head, entry.byBranch[pr.head] ?? [], entry.main))
    }
    Task.detached(priority: .utility) {
      var found: [Int: AgentSession] = [:]
      var learned: [String: AgentSession] = [:]
      for p in places { if let s = owned["\(p.repo.lowercased())|\(p.head)"] { found[p.id] = s } }
      let open = places.filter { found[$0.id] == nil && !$0.folders.isEmpty }
      if !open.isEmpty {
        let hits = await Writers.find(open.map { ($0.id, $0.main, $0.head, $0.folders) }, kinds: kinds)
        for p in open { if let s = hits[p.id] { found[p.id] = s; learned["\(p.repo.lowercased())|\(p.head)"] = s } }
      }
      for p in places where found[p.id] == nil { found[p.id] = before["\(p.repo.lowercased())|\(p.head)"] }
      let matches = found, more = learned
      await MainActor.run {
        let all = matches.filter { $0.value.kind.enabled }
        if self.byPR != all { self.byPR = all }
        if !more.isEmpty {
          self.seen.merge(more) { $1 }
          if let d = try? JSONEncoder().encode(self.seen) { try? d.write(to: self.seenURL) }
        }
        self.scanning = false
      }
    }
  }

  /// For each branch, the newest session of any of these agents that worked in one of its folders while the
  /// branch had work: from an hour before its first commit on. One agent process each, asked about every folder.
  nonisolated static func find(_ places: [(id: Int, main: String, head: String, folders: [String])], kinds: [AgentKind]) async -> [Int: AgentSession] {
    guard !kinds.isEmpty, !places.isEmpty else { return [:] }
    // Compute branch start dates ONCE per (main, head) outside the agent kind loop.
    var starts: [String: Date] = [:]
    for p in places {
      let k = p.main + "|" + p.head
      if starts[k] == nil {
        starts[k] = branchStart(p.main, p.head).map { $0.addingTimeInterval(-3600) } ?? .distantPast
      }
    }
    var found: [Int: AgentSession] = [:]
    for kind in kinds {
      guard let c = await ACPConn.open(kind) else { continue }
      defer { c.close() }
      guard c.canList else { continue }
      for p in places {
        let since = starts[p.main + "|" + p.head] ?? .distantPast
        for f in p.folders {
          guard let s = await c.sessions(cwd: f).first(where: { $0.updated >= since && same($0.cwd, f) }) else { continue }
          if (found[p.id]?.updated ?? .distantPast) < s.updated { found[p.id] = s }
        }
      }
    }
    return found
  }

  nonisolated static func same(_ a: String, _ b: String) -> Bool {
    URL(fileURLWithPath: a).standardized.resolvingSymlinksInPath().path == URL(fileURLWithPath: b).standardized.resolvingSymlinksInPath().path
  }

  /// When the branch's first own commit was made, against the repository's main branch.
  nonisolated static func branchStart(_ folder: String, _ branch: String) -> Date? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", folder, "log", "--format=%ct", "origin/HEAD..\(branch)"]
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let last = String(data: d, encoding: .utf8)?.split(separator: "\n").last
    return last.flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) }
  }

  /// The handle a cloud agent answers to in a pull request comment, read from who opened the pull request.
  static func cloudHandle(_ login: String) -> String? {
    let l = login.lowercased()
    if l.hasPrefix("copilot") { return "@copilot" }
    if l.contains("devin") { return "@devin-ai-integration" }
    if l.contains("codex") || l.contains("chatgpt") { return "@codex" }
    if l.hasPrefix("claude") { return "@claude" }
    if l.hasPrefix("cursor") { return "@cursor" }
    return nil
  }
}

/// One turn Perch drives in an agent's session: a review sent back, or a task started. It shows what the agent
/// says and does, and asks you when the agent asks for permission.
@MainActor
final class AgentRun: ObservableObject, Identifiable {
  enum State: Equatable { case starting, working, done, failed(String), stopped }
  struct Ask: Identifiable {
    let id: UUID
    let title: String
    let options: [(id: String, name: String, allow: Bool)]
    let answer: (String?) -> Void
  }

  let id = UUID()
  let kind: AgentKind
  let title: String
  let prID: Int?
  let cwd: String
  @Published private(set) var sessionId: String?
  @Published private(set) var state: State = .starting
  @Published private(set) var said = ""
  @Published private(set) var steps: [String] = []
  @Published private var requests: [Ask] = []
  var ask: Ask? { requests.first }
  let started = Date()
  private var conn: ACPConn?

  init(kind: AgentKind, title: String, prID: Int?, cwd: String, sessionId: String? = nil) {
    self.kind = kind; self.title = title; self.prID = prID; self.cwd = cwd; self.sessionId = sessionId
  }

  var busy: Bool { state == .starting || state == .working }

  /// Picks the session up (or starts one when there is none) and sends the prompt. `onStart` hears once: the
  /// session's id when the agent took the prompt, or nil when it could not start or was stopped first.
  func begin(_ prompt: String, onStart: ((String?) -> Void)? = nil) {
    Task {
      guard state == .starting else { onStart?(nil); return }
      let opened = await ACPConn.open(kind, cwd: cwd)
      guard state == .starting else { opened?.close(); onStart?(nil); return }
      guard let c = opened else { finish(.failed("\(kind.title) did not start")); onStart?(nil); return }
      conn = c
      defer { c.close(); conn = nil }
      // The connection holds these, and the run holds the connection, so they keep only a weak hold on the run.
      weak let me = self
      c.onUpdate = { u in Task { @MainActor in me?.update(u) } }
      c.onAsk = { params in
        await withCheckedContinuation { (k: CheckedContinuation<String?, Never>) in
          Task { @MainActor in
            guard let me else { k.resume(returning: nil); return }
            me.asked(params) { k.resume(returning: $0) }
          }
        }
      }
      let sid: String
      if let have = sessionId {
        guard await c.reopen(AgentSession(kind: kind, id: have, cwd: cwd, title: title, updated: Date()), mcp: PerchTools.servers) else {
          finish(.failed("Could not pick up the session")); onStart?(nil); return
        }
        sid = have
      } else {
        guard let new = await c.newSession(cwd: cwd, mcp: PerchTools.servers) else {
          finish(.failed("Could not start a session")); onStart?(nil); return
        }
        sid = new
      }
      // Stop pressed, or the agent turned off in Perch, while it was starting: the prompt never goes.
      guard state == .starting, kind.enabled else { finish(.stopped); onStart?(nil); return }
      sessionId = sid
      state = .working
      onStart?(sid)
      guard state == .working else { return }
      let stop = await c.prompt(sid, prompt)
      guard let stop else { finish(.failed("\(kind.title) quit")); return }
      finish(stop == "error" ? .failed("The turn ended with an error") : .done)
    }
  }

  func stop() {
    guard busy else { return }
    if let sid = sessionId { conn?.cancel(sid) }
    finish(.stopped)
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [conn] in conn?.close() }
  }

  private func finish(_ terminal: State) {
    guard busy else { return }
    state = terminal
    while let pending = ask { pending.answer(nil) }
    AgentRuns.shared.finished(self)
  }

  private func update(_ params: [String: Any]) {
    guard busy else { return }
    guard let u = params["update"] as? [String: Any], let kind = u["sessionUpdate"] as? String else { return }
    switch kind {
    case "agent_message_chunk":
      if let t = (u["content"] as? [String: Any])?["text"] as? String { said += t; if said.count > 8000 { said = String(said.suffix(6000)) } }
    case "tool_call":
      if let t = u["title"] as? String, !t.isEmpty { steps.append(t); if steps.count > 40 { steps.removeFirst() } ; said += said.isEmpty || said.hasSuffix("\n") ? "" : "\n" }
    default: break
    }
  }

  func asked(_ params: [String: Any], answer: @escaping (String?) -> Void) {
    guard busy else { answer(nil); return }
    let call = params["toolCall"] as? [String: Any]
    let title = call?["title"] as? String ?? "The agent asks to go on"
    let options = (params["options"] as? [[String: Any]] ?? []).compactMap { o -> (String, String, Bool)? in
      guard let id = o["optionId"] as? String else { return nil }
      return (id, o["name"] as? String ?? id, (o["kind"] as? String ?? "").hasPrefix("allow"))
    }
    let id = UUID()
    requests.append(Ask(id: id, title: title, options: options.map { (id: $0.0, name: $0.1, allow: $0.2) }) { [weak self] pick in
      guard let self, self.ask?.id == id else { return }
      self.requests.removeFirst()
      answer(pick)
      if self.busy, self.ask != nil { AgentRuns.shared.needsYou(self) }
    })
    if requests.count == 1 { AgentRuns.shared.needsYou(self) }
  }
}

/// Every turn Perch is driving, newest first. Finished ones stay a while so you can read what the agent said.
@MainActor
final class AgentRuns: ObservableObject {
  static let shared = AgentRuns()
  @Published private(set) var all: [AgentRun] = []
  var onNeedsYou: ((AgentRun) -> Void)?
  var onFinished: ((AgentRun) -> Void)?

  func run(for prID: Int) -> AgentRun? { all.first { $0.prID == prID } }
  var working: [AgentRun] { all.filter(\.busy) }

  @discardableResult
  func start(kind: AgentKind, title: String, prID: Int?, cwd: String, session: String?, prompt: String, onStart: ((String?) -> Void)? = nil) -> AgentRun {
    let r = AgentRun(kind: kind, title: title, prID: prID, cwd: cwd, sessionId: session)
    all.insert(r, at: 0)
    r.begin(prompt, onStart: onStart)
    let cut = Date().addingTimeInterval(-6 * 3600)
    all.removeAll { !$0.busy && $0.started < cut }
    objectWillChange.send()
    return r
  }

  /// Starts a turn and waits until the agent took the prompt. False when it could not start, or when the agent
  /// is turned off in Perch.
  func reach(kind: AgentKind, title: String, prID: Int?, cwd: String, session: String?, prompt: String) async -> Bool {
    guard kind.enabled else { return false }
    return await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
      start(kind: kind, title: title, prID: prID, cwd: cwd, session: session, prompt: prompt) { k.resume(returning: $0 != nil) }
    }
  }

  func needsYou(_ r: AgentRun) { objectWillChange.send(); onNeedsYou?(r) }
  func finished(_ r: AgentRun) { objectWillChange.send(); onFinished?(r) }
}
