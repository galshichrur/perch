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
  private var last = Date.distantPast

  /// The file the lines go in, and the words Perch looks for to know they are there.
  static let marker = "perch_check"
  static let lines = """
  ## Before you say a change is done

  Call the `perch_check` tool (Perch's MCP server) on your branch, then fix or explain everything it reports. \
  Never delete, skip or weaken a test to make the check pass.
  """

  var agentsDone: Bool { supported.contains { agents[$0] == .on } }
  var reposDone: Bool { !Repos.all.isEmpty && Repos.all.allSatisfy { repos[$0] == .has } }
  var steps: [Bool] { [agentsDone, reposDone, back] }
  var done: Int { steps.filter { $0 }.count }
  var complete: Bool { done == steps.count }

  /// The one thing to do next, in a few words, or nil when all is set.
  var next: String? {
    if !agentsDone { return "Connect your agents, so they can check their own work" }
    if !reposDone { return "Ask your repositories to use the check" }
    if !back { return "Send reviews back to the agent that wrote the change" }
    return nil
  }

  /// Looks at the agents and the repositories again, at most once a minute unless forced.
  func refresh(force: Bool = false) async {
    back = Settings.relayReviews
    guard force || Date().timeIntervalSince(last) > 60 else { return }
    last = Date()
    if demo {
      kinds = [.claude, .codex]; supported = kinds
      agents = [.claude: .on, .codex: .off]
      repos = Dictionary(uniqueKeysWithValues: Repos.all.enumerated().map { ($1, $0 == 0 ? Rule.has : .missing) })
      known = true
      return
    }
    kinds = AgentKind.onMac
    supported = PerchToolsInstall.supported
    for k in supported where agents[k] != .busy {
      agents[k] = await PerchToolsInstall.has(k) ? .on : .off
    }
    for r in Repos.all {
      switch repos[r] { case .busy, .opened: continue; default: break }
      repos[r] = await Self.rule(in: r)
    }
    known = true
  }

  func connect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let me = Bundle.main.executablePath, let (path, args) = PerchToolsInstall.command(k, me: me) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) ? .on : .failed
    if agents[k] == .on { Feel.play(.sent) }
  }

  func disconnect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let (path, args) = PerchToolsInstall.removal(k) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) ? .failed : .off
  }

  /// Reads whether the repository's main branch already asks agents to call the check, or a pull request of
  /// Perch's that does is open.
  private static func rule(in r: String) async -> Rule {
    let gh = Config.gh
    for f in ["AGENTS.md", "CLAUDE.md"] {
      let o = await run(gh, ["api", "repos/\(r)/contents/\(f)", "--jq", ".content"], timeout: 30)
      guard o.ok else { continue }
      let text = Data(base64Encoded: o.out.replacingOccurrences(of: "\n", with: "")).flatMap { String(data: $0, encoding: .utf8) } ?? ""
      if text.contains(marker) { return .has }
    }
    let owner = r.split(separator: "/").first.map(String.init) ?? ""
    let pr = await run(gh, ["api", "repos/\(r)/pulls?state=open&head=\(owner):\(branch)", "--jq", ".[0].html_url // empty"], timeout: 30)
    let url = pr.out.trimmingCharacters(in: .whitespacesAndNewlines)
    if pr.ok, !url.isEmpty { return .opened(url) }
    return pr.ok ? .missing : .failed
  }

  private static let branch = "perch/check-before-done"

  /// Opens a pull request that adds the lines to the repository's AGENTS.md (or CLAUDE.md when that is the only
  /// one), on a branch of its own. Nothing changes on the main branch until you merge it.
  func ask(_ r: String) async {
    let ok = await Asking.ask(.github, key: "", title: "Open a pull request in \(Repos.shortName(r))?",
                              body: "It adds four lines to the file your agents read first, asking them to call Perch's check before they say a change is done. Nothing changes until you merge it.",
                              allow: "Open the pull request", once: false)
    guard ok else { return }
    repos[r] = .busy
    let gh = Config.gh, b = Self.branch
    func api(_ a: [String]) async -> (out: String, ok: Bool) {
      let o = await run(gh, ["api"] + a, timeout: 60)
      return (o.out.trimmingCharacters(in: .whitespacesAndNewlines), o.ok)
    }
    let base = await api(["repos/\(r)", "--jq", ".default_branch"])
    let sha = await api(["repos/\(r)/git/ref/heads/\(base.out)", "--jq", ".object.sha"])
    guard base.ok, sha.ok, !sha.out.isEmpty else { repos[r] = .failed; return }
    // The branch may be left from an earlier try. Then it is used as it is.
    _ = await api(["-X", "POST", "repos/\(r)/git/refs", "-f", "ref=refs/heads/\(b)", "-f", "sha=\(sha.out)"])
    var file = "AGENTS.md", old = "", fileSha = ""
    for f in ["AGENTS.md", "CLAUDE.md"] {
      let o = await api(["repos/\(r)/contents/\(f)?ref=\(b)", "--jq", "[.sha, .content] | @tsv"])
      let parts = o.out.split(separator: "\t", maxSplits: 1).map(String.init)
      guard o.ok, parts.count == 2 else { continue }
      file = f; fileSha = parts[0]
      old = Data(base64Encoded: parts[1].replacingOccurrences(of: "\\n", with: "").replacingOccurrences(of: "\n", with: "")).flatMap { String(data: $0, encoding: .utf8) } ?? ""
      break
    }
    let text = (old.isEmpty ? "" : old.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n") + Self.lines + "\n"
    var put = ["-X", "PUT", "repos/\(r)/contents/\(file)", "-f", "message=Ask agents to call Perch's check before they say done",
               "-f", "content=\(Data(text.utf8).base64EncodedString())", "-f", "branch=\(b)"]
    if !fileSha.isEmpty { put += ["-f", "sha=\(fileSha)"] }
    guard await api(put).ok else { repos[r] = .failed; return }
    let pr = await api(["-X", "POST", "repos/\(r)/pulls", "-f", "title=Ask agents to call Perch's check before they say done",
                        "-f", "head=\(b)", "-f", "base=\(base.out)",
                        "-f", "body=Adds a short section to \(file). Every coding agent that works in this repository reads it, and calls Perch's `perch_check` tool before it says a change is done: deleted or weakened tests, CI changes and one-way doors are found before the pull request opens.",
                        "--jq", ".html_url"])
    repos[r] = pr.ok && !pr.out.isEmpty ? .opened(pr.out) : .failed
    if pr.ok { Feel.play(.sent) }
  }
}

// MARK: - The picture

/// The loop, as four stops: you build in your own app, the agent checks itself, you decide on the Finish line,
/// and a fix goes back to the same chat. A stop is lit when what it needs is set up.
struct BuildLoop: View {
  @ObservedObject var way: BuildWay
  var big = true

  private struct Stop: Identifiable { let id: Int; let icon: String; let title: String; let words: String; let tint: Color; let lit: Bool }

  private var stops: [Stop] {
    [Stop(id: 0, icon: "bubble.left.and.text.bubble.right.fill", title: "You build", words: "In T3 Code, Orca or a terminal", tint: .accentColor, lit: true),
     Stop(id: 1, icon: "checkmark.shield.fill", title: "It checks itself", words: "Perch's check, before it says done", tint: Status.approved.color, lit: way.agentsDone && way.reposDone),
     Stop(id: 2, icon: "flag.checkered", title: "You decide", words: "Only what needs you, on the Finish line", tint: Ask.new.color, lit: true),
     Stop(id: 3, icon: "arrow.uturn.backward", title: "A fix goes back", words: "To the same chat, up to 3 rounds", tint: Color(red: 0.94, green: 0.73, blue: 0.24), lit: way.back)]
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

/// On the Finish line until all is set: the loop in small, how far along you are, and the one step to take.
struct BuildStrip: View {
  @ObservedObject var way = BuildWay.shared

  var body: some View {
    if way.known, let next = way.next {
      Button { SetupView.open(.t3) } label: {
        HStack(spacing: z(14)) {
          BuildLoop(way: way, big: false)
          VStack(alignment: .leading, spacing: z(2)) {
            Text("\(way.done) of 3 set up for building with agents").font(.system(size: Zoom.s * 13, weight: .semibold))
            Text(next).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: z(8))
          Text("Set up").font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(Color.accentColor)
            .padding(.horizontal, z(12)).frame(height: z(28))
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
        }
        .padding(.horizontal, z(14)).padding(.vertical, z(12))
        .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        .contentShape(Rectangle())
      }
      .buttonStyle(Press())
      .help("What your agents need so their work comes back checked")
    }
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
      Text("Build wherever you like. With these three steps set, every agent checks its own change before it says done, and a review that asks for a fix goes back to it. You only see work that is ready.")
        .font(.system(size: Zoom.s * 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      BuildLoop(way: way).padding(.vertical, z(18)).padding(.horizontal, z(10))
        .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      step(1, "Connect your agents", done: way.agentsDone,
           note: "Adds Perch's check to each agent's own tools. Every chat has it then, in any app. Disconnect takes it out again.") {
        agentRows
      }
      step(2, "Ask in each repository", done: way.reposDone,
           note: "A few lines in AGENTS.md ask every agent that works there to call the check before it says done. Perch opens a pull request with them, and nothing changes until you merge it.") {
        repoRows
        Button { withAnimation(.snappy(duration: 0.2)) { showLines.v.toggle() } } label: {
          HStack(spacing: z(6)) {
            Image(systemName: "chevron.right").font(.system(size: Zoom.s * 10, weight: .bold)).rotationEffect(.degrees(showLines.v ? 90 : 0))
            Text("The lines, to add them yourself")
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
           note: "When a review asks for a change, Perch hands it to the session that wrote the pull request, in whichever app it runs. After 3 rounds it stops and asks you.") {
        Toggle("Send a review back to the agent that wrote the pull request", isOn: $relay)
      }
    }
    .task { await way.refresh(force: true) }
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
        Text(!can ? "Has the check in the sessions Perch starts" : link == .on ? "Connected. Every chat can call the check" : link == .failed ? "That did not work. Try again" : link == nil || link == .checking ? "Looking" : "Not connected")
      } trailing: {
        if can {
          switch link {
          case .busy, .checking, nil: ProgressView().controlSize(.small)
          case .on: Button("Disconnect") { Task { await way.disconnect(k) } }
          default: Button("Connect") { Task { await way.connect(k) } }.buttonStyle(.borderedProminent)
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
    ForEach(Repos.all, id: \.self) { r in
      let rule = way.repos[r]
      row {
        Image(systemName: "shippingbox.fill").font(.system(size: Zoom.s * 14)).foregroundStyle(.secondary).frame(width: z(24))
      } title: { Text(Repos.shortName(r)) } words: {
        switch rule {
        case .has: Text("Its agents are asked to call the check")
        case .opened: Text("Pull request open. Merge it to finish")
        case .failed: Text("Could not read it. Try again")
        case .missing: Text("Not asked yet")
        default: Text("Looking")
        }
      } trailing: {
        switch rule {
        case .has: Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.approved.color)
        case .opened(let url): Button("View") { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
        case .busy, .checking, nil: ProgressView().controlSize(.small)
        default: Button("Open a pull request") { Task { await way.ask(r) } }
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
