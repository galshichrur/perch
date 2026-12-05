// How to build with agents, and how far this Mac is set up for it. You build wherever you like: T3 Code, Orca,
// a terminal. Three things make every agent there work the right way, and Perch can check and set up each one:
// 1. the agents have Perch's check among their tools, 2. each repository asks them to call it before they say
// done, 3. a review that asks for a fix goes back to the agent that wrote the change.
import AppKit
import SwiftUI

@MainActor
final class BuildWay: ObservableObject {
  static let shared = BuildWay()

  enum Link: Equatable { case checking, on, off, busy, failed }
  enum Rule: Equatable { case checking, has, missing, busy, opened(String), failed }

  @Published private(set) var agents: [AgentKind: Link] = [:]
  @Published private(set) var repos: [String: Rule] = [:]
  @Published private(set) var back = Settings.relayReviews
  /// The agents on this Mac, and those Perch can add its check to. Read while refreshing, never while drawing:
  /// the first look for a tool reads the shell's environment.
  @Published private(set) var kinds: [AgentKind] = []
  @Published private(set) var supported: [AgentKind] = []
  /// False until the first look is over, so nothing reads "not set up" before Perch knows.
  @Published private(set) var known = false
  /// Repositories you said not to ask. They count as done, and the page can ask them again.
  @Published private(set) var skipped = Set(UserDefaults.standard.stringArray(forKey: "buildSkipped") ?? [])
  /// True once you closed the strip on the Finish line. It never comes back on its own: the sidebar keeps the count.
  @Published private(set) var stripClosed = UserDefaults.standard.bool(forKey: "buildStripClosed")
  private var last = Date.distantPast

  /// The section a repository's AGENTS.md (or CLAUDE.md) carries, asking its agents to call the check.
  static let lines = """
  ## Before you say a change is done or open a pull request

  Call the `perch_check` tool (Perch's MCP server) on your branch first. Fix or explain everything it \
  reports. Never delete, skip or weaken a test to make the check pass.
  """

  /// True when a file asks agents to call the check: "call" before `perch_check` in one sentence, with no
  /// "not" or "never" in between. A file that only mentions it, or says not to call it, does not count.
  static func asks(_ text: String) -> Bool {
    guard let re = try? NSRegularExpression(pattern: "\\bcall\\b[^.\\n]{0,40}perch_check", options: [.caseInsensitive]) else { return false }
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).contains { m in
      let said = (Range(m.range, in: text).map { String(text[$0]) } ?? "").lowercased()
      return !said.contains(" not ") && !said.contains("n't") && !said.contains("never")
    }
  }

  /// One connected agent is enough: you connect the ones you use. With only agents Perch cannot add its check to,
  /// the sessions Perch starts carry it, so that counts too.
  var agentsDone: Bool { supported.isEmpty ? !kinds.isEmpty : supported.contains { agents[$0] == .on } }
  /// Your part of a repository is done once it asks, a pull request that asks waits for your merge, or you skipped it.
  func repoDone(_ r: String) -> Bool {
    if skipped.contains(r) { return true }
    switch repos[r] { case .has?, .opened?: return true; default: return false }
  }
  var reposDone: Bool { !Repos.all.isEmpty && Repos.all.allSatisfy(repoDone) }
  /// Repositories with nothing done yet, the ones a button can still ask.
  var reposLeft: [String] { Repos.all.filter { repos[$0] == .missing && !skipped.contains($0) } }
  var steps: [Bool] { [agentsDone, reposDone, back] }
  var done: Int { steps.filter { $0 }.count }
  var complete: Bool { done == steps.count }

  /// The one thing to do next, in a few words, or nil when all is set.
  var next: String? {
    if !agentsDone { return "Connect the agent you build with, so it checks its own work" }
    if !reposDone {
      let left = Repos.all.filter { !repoDone($0) }.map(Repos.shortName)
      return left.count == 1 ? "Ask \(left[0]) to use the check" : "Ask \(left.count) repositories to use the check"
    }
    if !back { return "Turn on sending reviews back to the agent" }
    return nil
  }

  func skip(_ r: String, _ on: Bool) {
    if on { skipped.insert(r) } else { skipped.remove(r) }
    UserDefaults.standard.set(Array(skipped), forKey: "buildSkipped")
  }

  func closeStrip() {
    stripClosed = true
    UserDefaults.standard.set(true, forKey: "buildStripClosed")
  }

  /// Looks at the agents and the repositories again, at most once a minute unless forced. A pull request Perch
  /// opened is read again too: once it is merged the repository is done, once it is closed it is not.
  func refresh(force: Bool = false) async {
    back = Settings.relayReviews
    guard force || Date().timeIntervalSince(last) > 60 else { return }
    last = Date()
    if demo {
      // The pictures of the app show it set up, the way it looks after the first day.
      kinds = [.claude, .codex]; supported = kinds
      agents = [.claude: .on, .codex: .on]
      repos = Dictionary(uniqueKeysWithValues: Repos.all.map { ($0, Rule.has) })
      back = true
      known = true
      return
    }
    kinds = AgentKind.onMac
    supported = PerchToolsInstall.supported
    for k in supported where agents[k] != .busy {
      switch await PerchToolsInstall.has(k) { case true?: agents[k] = .on; case false?: agents[k] = .off; case nil: agents[k] = .failed }
    }
    for r in Repos.all where repos[r] != .busy { repos[r] = await Self.rule(in: r) }
    known = true
  }

  func connect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let me = Bundle.main.executablePath, let (path, args) = PerchToolsInstall.command(k, me: me) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == true ? .on : .failed
    if agents[k] == .on { Feel.play(.sent) }
  }

  func disconnect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let (path, args) = PerchToolsInstall.removal(k) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == false ? .off : .failed
  }

  /// A file in a repository, as GitHub has it: its sha and text, not there, or not read. A file that could not
  /// be read is never taken for one that is missing.
  private enum Read { case file(sha: String, text: String), none, failed }

  private static func read(_ r: String, _ f: String, ref: String? = nil) async -> Read {
    let path = "repos/\(r)/contents/\(f)" + (ref.map { "?ref=\($0)" } ?? "")
    let o = await run(Config.gh, ["api", path, "--jq", "[.sha, .content] | @tsv"], timeout: 30, mergeErr: true)
    guard o.ok else { return o.out.contains("HTTP 404") ? .none : .failed }
    let parts = o.out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t", maxSplits: 1).map(String.init)
    guard parts.count == 2, let d = Data(base64Encoded: parts[1].replacingOccurrences(of: "\\n", with: "")),
          let text = String(data: d, encoding: .utf8) else { return .failed }
    return .file(sha: parts[0], text: text)
  }

  /// Whether the repository's main branch already asks agents to call the check, or a pull request of Perch's
  /// that does is open.
  private static func rule(in r: String) async -> Rule {
    var failed = false
    for f in ["AGENTS.md", "CLAUDE.md"] {
      switch await read(r, f) {
      case .file(_, let text): if asks(text) { return .has }
      case .none: break
      case .failed: failed = true
      }
    }
    let pr = await run(Config.gh, ["api", "repos/\(r)/pulls?state=open&per_page=100",
                                   "--jq", "[.[] | select(.head.ref | startswith(\"\(prefix)\"))][0].html_url // empty"], timeout: 30)
    let url = pr.out.trimmingCharacters(in: .whitespacesAndNewlines)
    if pr.ok, !url.isEmpty { return .opened(url) }
    return pr.ok && !failed ? .missing : .failed
  }

  /// Every try gets a new branch under this name, made from the main branch, so a branch is never shared with
  /// other work and a second try never adds the section twice.
  private static let prefix = "perch/check-before-done"

  /// Opens a pull request that adds the section to the repository's AGENTS.md, or to CLAUDE.md when that is the
  /// only one there, on a new branch. Nothing changes on the main branch until you merge it.
  func ask(_ r: String) async {
    guard await confirm([r]) else { return }
    await open(r)
  }

  /// One question for every repository not asked yet, then a pull request in each.
  func askAll() async {
    let left = reposLeft
    guard !left.isEmpty, await confirm(left) else { return }
    for r in left { await open(r) }
  }

  private func confirm(_ rs: [String]) async -> Bool {
    let names = rs.map(Repos.shortName)
    return await Asking.ask(.github, key: "", title: rs.count == 1 ? "Open a pull request in \(names[0])?" : "Open a pull request in \(rs.count) repositories?",
                            body: (rs.count == 1 ? "It adds" : "Each one, in \(names.joined(separator: ", ")), adds") + " a short section to AGENTS.md (or CLAUDE.md, when that is the file there), asking agents to call Perch's check before they say a change is done. Nothing changes until you merge it.",
                            allow: rs.count == 1 ? "Open the pull request" : "Open \(rs.count) pull requests", once: false)
  }

  private func open(_ r: String) async {
    repos[r] = .busy
    let b = Self.prefix + "-" + String(Int(Date().timeIntervalSince1970))
    func api(_ a: [String]) async -> (out: String, ok: Bool) {
      let o = await run(Config.gh, ["api"] + a, timeout: 60)
      return (o.out.trimmingCharacters(in: .whitespacesAndNewlines), o.ok)
    }
    let base = await api(["repos/\(r)", "--jq", ".default_branch"])
    let sha = await api(["repos/\(r)/git/ref/heads/\(base.out)", "--jq", ".object.sha"])
    guard base.ok, sha.ok, !sha.out.isEmpty,
          await api(["-X", "POST", "repos/\(r)/git/refs", "-f", "ref=refs/heads/\(b)", "-f", "sha=\(sha.out)"]).ok else { repos[r] = .failed; return }
    // Anything that goes wrong from here takes the new branch away again.
    func fail() async { _ = await api(["-X", "DELETE", "repos/\(r)/git/refs/heads/\(b)"]); repos[r] = .failed }
    var file = "AGENTS.md", old = "", fileSha = ""
    switch await Self.read(r, "AGENTS.md", ref: b) {
    case .file(let s, let t): fileSha = s; old = t
    case .failed: await fail(); return
    case .none:
      switch await Self.read(r, "CLAUDE.md", ref: b) {
      case .file(let s, let t): file = "CLAUDE.md"; fileSha = s; old = t
      case .failed: await fail(); return
      case .none: break
      }
    }
    let text = (old.isEmpty ? "" : old.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n") + Self.lines + "\n"
    var put = ["-X", "PUT", "repos/\(r)/contents/\(file)", "-f", "message=Ask agents to call Perch's check before they say done",
               "-f", "content=\(Data(text.utf8).base64EncodedString())", "-f", "branch=\(b)"]
    if !fileSha.isEmpty { put += ["-f", "sha=\(fileSha)"] }
    guard await api(put).ok else { await fail(); return }
    let pr = await api(["-X", "POST", "repos/\(r)/pulls", "-f", "title=Ask agents to call Perch's check before they say done",
                        "-f", "head=\(b)", "-f", "base=\(base.out)",
                        "-f", "body=Adds a short section to \(file) that asks coding agents working in this repository to call Perch's `perch_check` tool before they say a change is done or open a pull request. The check flags deleted, skipped or weakened tests, changes to how CI runs, and one-way doors such as migrations and secrets.",
                        "--jq", ".html_url"])
    guard pr.ok, !pr.out.isEmpty else { await fail(); return }
    repos[r] = .opened(pr.out)
    Feel.play(.sent)
  }
}

// MARK: - The picture

/// The loop, as four stops: you build in your own app, the agent checks itself, you decide on the Finish line,
/// and a fix goes back to the agent that wrote it. A stop is lit when what it needs is set up.
struct BuildLoop: View {
  @ObservedObject var way: BuildWay
  var big = true

  private struct Stop: Identifiable { let id: Int; let icon: String; let title: String; let words: String; let tint: Color; let lit: Bool }

  private var stops: [Stop] {
    [Stop(id: 0, icon: "bubble.left.and.text.bubble.right.fill", title: "You build", words: "In T3 Code, Orca or a terminal", tint: .accentColor, lit: true),
     Stop(id: 1, icon: "checkmark.shield.fill", title: "It checks itself", words: "Perch's check, before it says done", tint: Status.approved.color, lit: way.agentsDone && way.reposDone),
     Stop(id: 2, icon: "flag.checkered", title: "You decide", words: "On the Finish line", tint: Ask.new.color, lit: true),
     Stop(id: 3, icon: "arrow.uturn.backward", title: "A fix goes back", words: "To the agent that wrote it, up to 3 rounds", tint: Color(red: 0.94, green: 0.73, blue: 0.24), lit: way.back)]
  }

  var body: some View {
    VStack(spacing: z(6)) {
      stations
      if big { ret }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("How you build: \(way.done) of 3 steps set up")
  }

  /// The way back under the stops: from the last stop to the first, so the four read as a loop.
  private var ret: some View {
    let lit = way.back, tint = stops[3].tint, gap = z(40)
    return GeometryReader { g in
      let sw = (g.size.width - 3 * gap) / 4, x1 = sw / 2, x4 = g.size.width - sw / 2, y = g.size.height - 2, r = z(8)
      Path { p in
        p.move(to: CGPoint(x: x4, y: 0))
        p.addLine(to: CGPoint(x: x4, y: y - r))
        p.addQuadCurve(to: CGPoint(x: x4 - r, y: y), control: CGPoint(x: x4, y: y))
        p.addLine(to: CGPoint(x: x1 + r, y: y))
        p.addQuadCurve(to: CGPoint(x: x1, y: y - r), control: CGPoint(x: x1, y: y))
        p.addLine(to: CGPoint(x: x1, y: z(5)))
        p.move(to: CGPoint(x: x1 - z(4), y: z(9)))
        p.addLine(to: CGPoint(x: x1, y: z(4)))
        p.addLine(to: CGPoint(x: x1 + z(4), y: z(9)))
      }
      .stroke(lit ? tint.opacity(0.65) : Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: lit ? [] : [3, 4]))
    }
    .frame(height: z(22))
  }

  private var stations: some View {
    let d = big ? z(48) : z(26)
    return HStack(alignment: .top, spacing: 0) {
      ForEach(stops) { s in
        VStack(spacing: z(8)) {
          ZStack {
            Circle().fill(s.lit ? s.tint.opacity(0.16) : Color.primary.opacity(0.05))
            Circle().strokeBorder(s.lit ? s.tint.opacity(0.7) : Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: big ? 1.5 : 1, dash: s.lit ? [] : [3, 3]))
            Image(systemName: s.icon).font(.system(size: d * 0.38, weight: .semibold)).foregroundStyle(s.lit ? s.tint : Color.secondary)
          }
          .frame(width: d, height: d)
          .overlay(alignment: .bottomTrailing) {
            if big, s.lit, s.id == 1 || s.id == 3 {
              Image(systemName: "checkmark.circle.fill").font(.system(size: z(15))).foregroundStyle(Status.approved.color)
                .background(Circle().fill(deskColor).padding(z(1))).offset(x: z(3), y: z(3))
            }
          }
          if big {
            VStack(spacing: z(2)) {
              Text(s.title).font(.system(size: Zoom.s * 13, weight: .semibold)).foregroundStyle(s.lit ? Color.primary : Color.secondary)
              Text(s.lit || s.id == 0 || s.id == 2 ? s.words : "Not set up yet").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .frame(maxWidth: big ? .infinity : nil)
        if s.id < 3 {
          let next = stops[s.id + 1]
          Capsule().fill(s.lit && next.lit ? Status.approved.color.opacity(0.55) : Color.primary.opacity(0.12))
            .frame(width: big ? z(40) : z(10), height: big ? 2 : 1.5)
            .padding(.top, d / 2 - 1)
        }
      }
    }
  }
}

/// On the Finish line until you close it: the loop in small, how far along you are and the one step left. Once
/// all is set it says so, and Done takes it away for good.
struct BuildStrip: View {
  @ObservedObject var way = BuildWay.shared

  var body: some View {
    if way.known, !way.stripClosed {
      HStack(spacing: z(14)) {
        Button { SetupView.open(.t3) } label: {
          HStack(spacing: z(14)) {
            if way.complete {
              Image(systemName: "checkmark.circle.fill").font(.system(size: z(26))).foregroundStyle(Status.approved.color)
            } else {
              BuildLoop(way: way, big: false)
            }
            VStack(alignment: .leading, spacing: z(2)) {
              Text(way.complete ? "All set up" : "\(way.done) of 3 set up for building with agents").font(.system(size: Zoom.s * 13, weight: .semibold))
              Text(way.next ?? "Your agents check their own work, and fixes go back to them").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: z(8))
            if !way.complete {
              Text("Set up").font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                .padding(.horizontal, z(12)).frame(height: z(28))
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .help("What your agents need so their work comes back checked")
        if way.complete {
          Button("Done") { withAnimation(.easeOut(duration: 0.2)) { way.closeStrip() } }
            .font(.system(size: Zoom.s * 12.5, weight: .semibold)).buttonStyle(.plain).foregroundStyle(Status.approved.color)
            .padding(.horizontal, z(12)).frame(height: z(28))
            .background(Capsule().fill(Status.approved.color.opacity(0.14)))
        } else {
          IconButton(icon: "xmark", help: "Close. Build setup stays in Settings and in the sidebar") {
            withAnimation(.easeOut(duration: 0.2)) { way.closeStrip() }
          }
        }
      }
      .padding(.horizontal, z(14)).padding(.vertical, z(12))
      .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
      .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      .transition(.opacity)
    }
    EmptyView().task { await way.refresh() }
  }
}

// MARK: - The page in Settings

/// The whole picture and the three steps, each with its own switches and buttons.
struct BuildPage: View {
  @ObservedObject var way = BuildWay.shared
  @Binding var relay: Bool
  @StateObject private var showLines = Box(false)

  var body: some View {
    VStack(alignment: .leading, spacing: z(26)) {
      status
      BuildLoop(way: way).padding(.vertical, z(18)).padding(.horizontal, z(10))
        .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      step(1, "Connect your agents", done: way.agentsDone,
           note: "Adds Perch's check to each agent's own tools, so its chats can call it in any app. Disconnect takes it out again.") {
        agentRows
      }
      step(2, "Ask in each repository", done: way.reposDone,
           note: "A short section in AGENTS.md (or CLAUDE.md) asks the agents that work there to call the check before they say done. Perch opens a pull request with it, and nothing changes until you merge it.") {
        repoRows
        Button { withAnimation(.snappy(duration: 0.2)) { showLines.v.toggle() } } label: {
          HStack(spacing: z(6)) {
            Image(systemName: "chevron.right").font(.system(size: Zoom.s * 10, weight: .bold)).rotationEffect(.degrees(showLines.v ? 90 : 0))
            Text("The section, to add it yourself")
          }
          .font(.system(size: Zoom.s * 12.5, weight: .medium)).foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if showLines.v {
          HStack(alignment: .top) {
            Text(BuildWay.lines).font(.system(size: Zoom.s * 12, design: .monospaced)).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: z(8))
            IconButton(icon: "doc.on.doc", help: "Copy") {
              NSPasteboard.general.clearContents(); NSPasteboard.general.setString(BuildWay.lines, forType: .string); Feel.play(.step)
            }
          }
          .padding(z(12)).background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(0.05)))
        }
      }
      step(3, "Send reviews back", done: relay,
           note: "When a review asks for a change, Perch sends it to the agent session that wrote the pull request, when it finds one. After 3 rounds it stops and asks you.") {
        Toggle("Send a review back to the agent that wrote the pull request", isOn: $relay)
      }
    }
    .task { await way.refresh(force: true) }
  }

  /// Where you stand, in one line: all set, or the steps left.
  private var status: some View {
    let left = [way.agentsDone ? nil : "connect the agent you build with",
                way.reposDone ? nil : "ask your repositories",
                relay ? nil : "turn on sending reviews back"].compactMap { $0 }
    let waiting = Repos.all.filter { if case .opened? = way.repos[$0] { return true } else { return false } }.count
    return HStack(spacing: z(12)) {
      Image(systemName: left.isEmpty ? "checkmark.circle.fill" : "circle.dashed")
        .font(.system(size: z(22))).foregroundStyle(left.isEmpty ? Status.approved.color : Color.secondary)
      VStack(alignment: .leading, spacing: z(2)) {
        Text(!way.known ? "Looking at this Mac" : left.isEmpty ? "All set up" : "\(3 - left.count) of 3 done")
          .font(.system(size: Zoom.s * 15, weight: .semibold))
        Text(!way.known ? " " : left.isEmpty
             ? "Your agents check their own work, and a fix goes back to the agent that wrote it." + (waiting > 0 ? " Merge the \(waiting == 1 ? "pull request" : "\(waiting) pull requests") Perch opened to finish." : "")
             : "Left: " + left.joined(separator: ", ") + ".")
          .font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(z(16))
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(left.isEmpty && way.known ? Status.approved.color.opacity(0.1) : Tone.card))
  }

  @ViewBuilder private var agentRows: some View {
    let kinds = way.kinds
    if way.known, kinds.isEmpty {
      Text("No coding agent on this Mac yet. Perch works with Claude Code, Codex, Gemini, Copilot and OpenCode.").foregroundStyle(.secondary)
    }
    ForEach(kinds) { k in
      let link = way.agents[k]
      let can = way.supported.contains(k)
      row {
        AgentGlyph(kind: k, size: z(24))
      } title: { Text(k.title) } words: {
        Text(!can ? "Has the check in the sessions Perch starts" : link == .on ? "Connected. Its chats can call the check" : link == .failed ? "That did not work. Try again" : link == nil || link == .checking ? "Looking" : way.agentsDone ? "Optional. Connect it if you build with it too" : "Not connected")
      } trailing: {
        if can {
          switch link {
          case .busy, .checking, nil: ProgressView().controlSize(.small)
          case .on: Button("Disconnect") { Task { await way.disconnect(k) } }
          default:
            if way.agentsDone { Button("Connect") { Task { await way.connect(k) } } }
            else { Button("Connect") { Task { await way.connect(k) } }.buttonStyle(.borderedProminent) }
          }
        } else {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.approved.color)
        }
      }
    }
  }

  @ViewBuilder private var repoRows: some View {
    if Repos.all.isEmpty {
      Text("Pick your repositories first, under Repositories.").foregroundStyle(.secondary)
    }
    let left = way.reposLeft.count
    if left > 1 {
      HStack {
        Text("\(left) not asked yet").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary)
        Spacer(minLength: z(8))
        Button("Ask all \(left)") { Task { await way.askAll() } }.buttonStyle(.borderedProminent)
      }
    }
    ForEach(Repos.all, id: \.self) { r in
      let rule = way.repos[r], skip = way.skipped.contains(r)
      row {
        Image(systemName: "shippingbox.fill").font(.system(size: Zoom.s * 14)).foregroundStyle(.secondary).frame(width: z(24))
      } title: { Text(Repos.shortName(r)) } words: {
        switch rule {
        case _ where skip && rule != .has: Text("Skipped")
        case .has: Text("Its agents are asked to call the check")
        case .opened: Text("Done on your side. It starts once you merge the pull request")
        case .failed: Text("Could not read it. Try again")
        case .missing: Text("Not asked yet")
        default: Text("Looking")
        }
      } trailing: {
        switch rule {
        case _ where skip && rule != .has: Button("Ask it after all") { way.skip(r, false) }.buttonStyle(.plain).foregroundStyle(.secondary)
        case .has: Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.approved.color)
        case .opened(let url):
          HStack(spacing: z(10)) {
            Button("View") { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.approved.color.opacity(0.6))
          }
        case .busy, .checking, nil: ProgressView().controlSize(.small)
        case .failed: Button("Try again") { Task { await way.refresh(force: true) } }
        default:
          HStack(spacing: z(10)) {
            Button("Skip") { way.skip(r, true) }.buttonStyle(.plain).foregroundStyle(.secondary)
            Button("Open a pull request") { Task { await way.ask(r) } }
          }
        }
      }
    }
  }

  private func row<L: View, T: View, W: View, R: View>(@ViewBuilder _ lead: () -> L, @ViewBuilder title: () -> T,
                                                       @ViewBuilder words: () -> W, @ViewBuilder trailing: () -> R) -> some View {
    HStack(spacing: z(12)) {
      lead()
      VStack(alignment: .leading, spacing: z(1)) {
        title().font(.system(size: Zoom.s * 13.5, weight: .semibold))
        words().font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
      }
      Spacer(minLength: z(8))
      trailing()
    }
  }

  private func step<C: View>(_ n: Int, _ title: String, done: Bool, note: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: z(10)) {
      HStack(spacing: z(10)) {
        ZStack {
          Circle().fill(done ? Status.approved.color : Color.primary.opacity(0.08))
          if done { Image(systemName: "checkmark").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(.white) }
          else { Text("\(n)").font(.system(size: Zoom.s * 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary) }
        }
        .frame(width: z(24), height: z(24))
        Text(title).font(.system(size: Zoom.s * 16, weight: .semibold))
      }
      VStack(alignment: .leading, spacing: z(14)) { content() }
        .padding(z(16)).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      Text(note).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, z(4))
    }
  }
}
