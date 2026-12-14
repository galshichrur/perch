// The finish line: every change on its way to main, yours and the ones you review, sorted by the one decision it
// needs from you, with that decision as its one button. Above them, the work on this Mac that has no pull request
// yet, so a builder working alone gets the same safe path without ever opening one by hand.
import AppKit
import SwiftUI

/// The decision a change needs.
enum Pile: Int, CaseIterable, Identifiable {
  case land, look, back, close, waiting
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .land: return "Land"
    case .look: return "Look"
    case .back: return "Send back"
    case .close: return "Close"
    case .waiting: return "Waiting"
    }
  }
  var hint: String {
    switch self {
    case .land: return "Green, checked, and easy to undo"
    case .look: return "Needs your eyes before it lands"
    case .back: return "Goes back to the agent that wrote it"
    case .close: return "Went back enough times, or went quiet"
    case .waiting: return "On checks, an agent or a person. Nothing to do"
    }
  }
  var color: Color {
    switch self {
    case .land: return Status.approved.color
    case .look: return Ask.new.color
    case .back: return Status.blocked.color
    case .close: return Color.gray
    case .waiting: return Color.secondary
    }
  }
}

extension PRStore {
  /// Where a pull request belongs on the finish line, and the short reason.
  func pile(_ pr: PR) -> (Pile, String) {
    if let ask = pr.ask { return ask.yours ? (.look, "Asks for your review") : (.waiting, "Waiting on another reviewer") }
    if AgentRuns.shared.run(for: pr.id)?.busy == true { return (.waiting, "The agent is on it") }
    let proof = self.proof(pr.id)
    let stale = (ISO8601DateFormatter().date(from: pr.updatedAt).map { Date().timeIntervalSince($0) > 14 * 86400 }) ?? false
    if merging[pr.id] != nil || pr.canMerge {
      if let why = proof?.oneWay { return (.look, "Approved, but it \(why)") }
      if let flag = proof?.flag { return (.look, "Approved. \(flag)") }
      return (.land, pr.heldWhy.isEmpty ? "Approved and green" : pr.heldWhy)
    }
    if pr.conflicting || pr.ciFailed || pr.status == .blocked {
      if sentBack(pr.id) >= Proof.rounds { return (.close, "Went back \(Proof.rounds) times. Rethink, take over, or close") }
      if stale { return (.close, "Quiet for two weeks") }
      if pr.conflicting { return (.back, "Conflicts with \(pr.base)") }
      if pr.ciFailed { return (.back, "Checks failed: \(pr.failedChecks)") }
      if relayed["\(pr.id)|\(pr.rounds.last?.key ?? "")"] != nil { return (.waiting, "Sent back. Its agent has it") }
      return (.back, pr.note.isEmpty ? "Changes asked" : pr.note)
    }
    if stale { return (.close, "Quiet for two weeks") }
    if pr.isDraft { return (.waiting, "Draft") }
    return (.waiting, pr.note.isEmpty ? (pr.status == .approved ? pr.heldWhy : "Waiting for review") : pr.note)
  }
}

// MARK: - Work on this Mac with no pull request yet

/// A branch on this Mac with commits of its own and no pull request, or commits that went straight to main.
struct LocalWork: Identifiable, Equatable {
  enum Kind: Equatable { case ready, working, unchecked }
  var id: String { folder + "|" + branch + "|" + (sha ?? "") }
  let kind: Kind
  let repo: String
  let folder: String
  let branch: String
  let title: String
  let ahead: Int
  let dirty: Int
  var sha: String? = nil
  var at: Date? = nil
  var author = ""
}

@MainActor
final class LocalWorks: ObservableObject {
  static let shared = LocalWorks()
  @Published private(set) var items: [LocalWork] = []
  @Published private(set) var landing: Set<String> = []
  private var last = Date.distantPast
  private var running = false
  /// What GitHub said about a branch or a commit, so each is asked once: has it a pull request.
  private var known: [String: Bool] = [:]
  private var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenWork") ?? [])

  private init() {
    guard demo else { return }
    let now = Date()
    items = [
      LocalWork(kind: .ready, repo: "acme/atlas", folder: "/demo/atlas-wt/csv", branch: "perch/export-invoices-csv", title: "Export invoices as CSV", ahead: 3, dirty: 0),
      LocalWork(kind: .working, repo: "acme/atlas", folder: "/demo/atlas-wt/dates", branch: "perch/relative-dates", title: "Show relative dates in the feed", ahead: 1, dirty: 4),
      LocalWork(kind: .unchecked, repo: "acme/atlas", folder: "/demo/atlas", branch: "main", title: "Rename the settings keys", ahead: 0, dirty: 0, sha: "9f3c2a1", at: now.addingTimeInterval(-1500), author: "you"),
    ]
  }

  func hide(_ w: LocalWork) {
    hidden.insert(w.id)
    UserDefaults.standard.set(Array(hidden), forKey: "hiddenWork")
    items.removeAll { $0.id == w.id }
  }

  /// Reads the projects on this Mac again, at most every two minutes unless forced.
  func scan(_ store: PRStore, force: Bool = false) {
    guard !demo, !running, force || Date().timeIntervalSince(last) > 120 else { return }
    running = true
    last = Date()
    let projects = Projects.load().map(\.folder)
    let open = Set(store.prs.map { "\($0.repo.lowercased())|\($0.head)" })
    let known = self.known, hidden = self.hidden
    Task.detached(priority: .utility) {
      var out: [LocalWork] = [], learned: [String: Bool] = [:]
      var seen = Set<String>()
      for root in projects {
        guard let repo = await MainActor.run(body: { Repos.named(LocalWorks.slug(Scan.origin(of: root))) }) else { continue }
        let base = LocalWorks.git(root, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]) .nonEmpty ?? "origin/main"
        let main = String(base.split(separator: "/").last ?? "main")
        // Every local branch with a commit in the last two weeks, checked out or not: switching back to main
        // does not hide a branch that still has work on it.
        var checkout: [String: String] = [:]
        for f in [root] + Scan.worktrees(of: root) { let b = Scan.branch(of: f); if !b.isEmpty, checkout[b] == nil { checkout[b] = f } }
        let weeks = Date().addingTimeInterval(-14 * 86400).timeIntervalSince1970
        let refs = LocalWorks.git(root, ["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)\t%(committerdate:unix)", "refs/heads"]).split(separator: "\n")
        for r in refs {
          let p = r.split(separator: "\t").map(String.init)
          guard p.count == 2, let at = TimeInterval(p[1]), at > weeks else { continue }
          let b = p[0]
          guard b != main, !seen.contains(repo + "|" + b), !open.contains("\(repo.lowercased())|\(b)") else { continue }
          seen.insert(repo + "|" + b)
          let f = checkout[b] ?? root
          let ahead = Int(LocalWorks.git(root, ["rev-list", "--count", "\(base)..\(b)"])) ?? 0
          guard ahead > 0 else { continue }
          let head = LocalWorks.git(root, ["rev-parse", b])
          let key = "\(repo)|\(b)|\(head)"
          var has = known[key] ?? learned[key]
          if has == nil {
            let owner = String(repo.split(separator: "/").first ?? "")
            let enc = "\(owner):\(b)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? b
            let res = await GitHub.rest("repos/\(repo)/pulls?head=\(enc)&state=all&per_page=1")
            if res.status == 200, let d = res.data, let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
              has = !arr.isEmpty
              learned[key] = has
            }
          }
          guard has == false else { continue }
          let dirty = checkout[b] == nil ? 0 : LocalWorks.git(f, ["status", "--porcelain"]).split(separator: "\n").count
          let w = LocalWork(kind: dirty > 0 ? .working : .ready, repo: repo, folder: f, branch: b,
                            title: LocalWorks.git(root, ["log", "-1", "--format=%s", b]), ahead: ahead, dirty: dirty)
          if !hidden.contains(w.id) { out.append(w) }
        }
        // Commits that went to main in the last two days with no pull request.
        // Commits on the local main that are not pushed yet have no pull request by definition.
        let fmt = "--format=%H\t%ct\t%an\t%s"
        let local = LocalWorks.git(root, ["log", "\(base)..\(main)", "--first-parent", fmt, "-n", "12"]).split(separator: "\n")
        let pushed = LocalWorks.git(root, ["log", base, "--first-parent", "--since=2.days", fmt, "-n", "12"]).split(separator: "\n")
        let unpushed = Set(local.compactMap { $0.split(separator: "\t").first.map(String.init) })
        for l in local + pushed {
          let p = l.split(separator: "\t", maxSplits: 3).map(String.init)
          guard p.count == 4 else { continue }
          let key = "\(repo)|\(p[0])"
          var has = unpushed.contains(p[0]) ? false : known[key] ?? learned[key]
          if has == nil {
            let res = await GitHub.rest("repos/\(repo)/commits/\(p[0])/pulls")
            if res.status == 200, let d = res.data, let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
              has = !arr.isEmpty
              learned[key] = has
            }
          }
          guard has == false else { continue }
          let w = LocalWork(kind: .unchecked, repo: repo, folder: root, branch: main, title: p[3], ahead: 0, dirty: 0,
                            sha: p[0], at: TimeInterval(p[1]).map { Date(timeIntervalSince1970: $0) }, author: p[2])
          if !hidden.contains(w.id) { out.append(w) }
        }
      }
      let found = out, more = learned
      await MainActor.run {
        self.known.merge(more) { a, _ in a }
        let visible = self.hidden == hidden ? found : found.filter { !self.hidden.contains($0.id) }
        if self.items != visible { self.items = visible }
        self.running = false
      }
    }
  }

  /// Pushes the branch and opens its pull request, with what Perch's check found as its proof. When the check is
  /// clean and nothing in it is a one-way door, it asks GitHub to merge it once its checks pass and its review rules
  /// are met. Everything else waits on the finish line like any pull request.
  func land(_ w: LocalWork, store: PRStore) {
    guard w.kind == .ready, !landing.contains(w.id) else { return }
    landing.insert(w.id)
    Task {
      defer { landing.remove(w.id) }
      let pushed = await run("/usr/bin/git", ["-C", w.folder, "push", "-u", "origin", w.branch], timeout: 120, mergeErr: true)
      guard pushed.ok else { store.flash("Could not push \(w.branch)"); Feel.play(.failed); return }
      // Checked is exactly what was pushed: the branch, against the one base the pull request goes to.
      let (files, base, commitLog) = await Task.detached { () -> ([DiffFile]?, String, String) in
        let base = PerchMCP.base(w.folder)
        let files = PerchMCP.committed(w.folder, ref: w.branch, base: base)
        let log = LocalWorks.git(w.folder, ["log", "--format=- %s", "\(base)..\(w.branch)"])
        return (files, base, log)
      }.value
      let report = files.map { PerchMCP.report($0, base: base, loose: 0) } ?? "Perch could not read the change against \(base)."
      let proof = Proof.fromDiff(files ?? [])
      let body = commitLog + "\n\n### Perch's check\n\n```\n" + report + "\n```\n"
      let made = await run(Config.gh, ["pr", "create", "--repo", w.repo, "--head", w.branch, "--title", w.title, "--body", body], timeout: 60, mergeErr: true, cwd: w.folder)
      guard made.ok else { store.flash("Could not open the pull request: " + String(made.out.prefix(80)), for: 5); Feel.play(.failed); return }
      // Lands by itself only on a check that ran, with no test weakened, no change to how checks run, no one-way door.
      let clean = files != nil && proof.oneWay == nil
        && !proof.facts.contains { $0.kind == .bad || ($0.kind == .warn && ($0.id.hasPrefix("test-") || $0.id == "ci")) }
      var auto = false
      if clean { auto = await run(Config.gh, ["pr", "merge", w.branch, "--repo", w.repo, "--auto", "--squash"], timeout: 60).ok }
      items.removeAll { $0.id == w.id }
      Feel.play(.sent)
      store.flash(auto ? "Opened. It lands by itself once its checks pass" : clean ? "Opened. It shows under Land once it is green" : "Opened. Perch's check found something: it waits under Look", for: 5)
      await store.refresh()
    }
  }

  nonisolated static func git(_ folder: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", folder] + args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? (String(data: d, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ""
  }

  /// "owner/name" from a remote's address.
  nonisolated static func slug(_ remote: String) -> String {
    var s = remote.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasSuffix(".git") { s.removeLast(4) }
    if let r = s.range(of: "github.com") { s = String(s[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ":/")) }
    return s
  }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }

// MARK: - The screen

struct FinishLine: View {
  @ObservedObject var store: PRStore
  let nav: Nav
  @ObservedObject private var listNav: ListNav
  @ObservedObject private var local = LocalWorks.shared
  @ObservedObject private var writers = Writers.shared
  @ObservedObject private var runs = AgentRuns.shared
  /// Waiting needs nothing from you, so it stays folded until you open it.
  @StateObject private var showWaiting = Box(false)
  /// One pile alone, picked on the bar at the top, or nil for all of them.
  @StateObject private var only = Box<Pile?>(nil)

  init(store: PRStore, nav: Nav) {
    self.store = store; self.nav = nav
    self._listNav = ObservedObject(wrappedValue: nav.list)
  }

  /// Everything the Finish line can show, before a repository or a pile is picked.
  static func everything(_ store: PRStore) -> [PR] {
    (store.prs + store.asks.filter { $0.ask != nil }).filter { !store.merged.contains($0.id) }
  }

  var body: some View {
    // One repository at a time, when you picked one: the rest is not shown at all.
    let all = Self.everything(store).filter { nav.focus == nil || $0.repo == nav.focus }
    let works = local.items.filter { nav.focus == nil || $0.repo.lowercased() == nav.focus?.lowercased() }
    let sorted = all.map { ($0, store.pile($0)) }
    // A picked pile that emptied shows everything again, so the list is never blank with rows in it.
    let only = sorted.contains(where: { $0.1.0 == self.only.v }) ? self.only.v : nil
    ScrollView {
      LazyVStack(alignment: .leading, spacing: z(18)) {
        BuildStrip()
        if !all.isEmpty || !works.isEmpty { bar(sorted.map(\.1.0), works.count) }
        if !works.isEmpty, only == nil { localSection(works) }
        if only == nil, !all.isEmpty, sorted.allSatisfy({ $0.1.0 == .waiting }), works.allSatisfy({ $0.kind == .working }) {
          Text("Nothing needs you right now.").font(.system(size: Zoom.s * 14, weight: .medium)).foregroundStyle(.secondary).padding(.leading, z(4))
        }
        ForEach(Pile.allCases) { p in
          let rows = sorted.filter { $0.1.0 == p }
          if !rows.isEmpty, only == nil || only == p {
            VStack(alignment: .leading, spacing: z(6)) {
              if p == .waiting {
                Button { withAnimation(.snappy(duration: 0.2)) { showWaiting.v.toggle() } } label: {
                  HStack(spacing: z(6)) {
                    head(p.title, p.hint, rows.count, p.color)
                    Image(systemName: "chevron.right").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(.tertiary)
                      .rotationEffect(.degrees(showWaiting.v ? 90 : 0))
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain)
              } else {
                head(p.title, p.hint, rows.count, p.color)
              }
              if p != .waiting || showWaiting.v || only == .waiting {
                ForEach(rows, id: \.0.id) { pr, why in FinishRow(store: store, nav: nav, pr: pr, pile: p, why: why.1, writer: writers.byPR[pr.id]) }
              }
            }
          }
        }
        if all.isEmpty && works.isEmpty {
          Text(nav.focus.map { "Nothing on its way to main in \(Repos.short($0))." } ?? "Nothing on its way to main. When an agent finishes a change, it shows here with the one thing it needs from you.")
            .font(.system(size: Zoom.s * 14)).foregroundStyle(.secondary).padding(.top, z(30)).frame(maxWidth: .infinity)
        }
      }
      .padding(.horizontal, z(20)).padding(.bottom, z(30))
    }
    .onAppear { local.scan(store) }
    .onChange(of: store.updated) { _, _ in local.scan(store) }
  }

  private func head(_ title: String, _ hint: String, _ n: Int, _ c: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: z(8)) {
      Text(title).font(.system(size: Zoom.s * 15, weight: .bold)).foregroundStyle(c == .secondary ? Color.primary : c)
      Text("\(n)").font(.system(size: Zoom.s * 13, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
      Text(hint).font(.system(size: Zoom.s * 12)).foregroundStyle(.tertiary).lineLimit(1)
    }
    .padding(.leading, z(4))
  }

  private func localSection(_ works: [LocalWork]) -> some View {
    VStack(alignment: .leading, spacing: z(6)) {
      head("On this Mac", "Work with no pull request yet", works.count, .primary)
      ForEach(works) { w in LocalRow(store: store, local: local, work: w) }
    }
  }

  /// Where everything stands, in one line: how many in each pile. A press shows that pile alone, a second
  /// press shows all again.
  private func bar(_ piles: [Pile], _ works: Int) -> some View {
    HStack(spacing: z(6)) {
      chip(nil, "All", piles.count + works, .secondary)
      ForEach(Pile.allCases) { p in
        let n = piles.filter { $0 == p }.count
        if n > 0 { chip(p, p.title, n, p.color) }
      }
      Spacer(minLength: 0)
    }
  }

  private func chip(_ p: Pile?, _ title: String, _ n: Int, _ c: Color) -> some View {
    let on = only.v == p
    return Button { Feel.play(.step); only.v = on ? nil : p } label: {
      HStack(spacing: z(6)) {
        if p != nil { Circle().fill(c).frame(width: z(7), height: z(7)) }
        Text(title).font(.system(size: Zoom.s * 12.5, weight: on ? .semibold : .medium))
        Text("\(n)").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
      }
      .foregroundStyle(on ? Color.primary : Color.primary.opacity(0.75))
      .padding(.horizontal, z(10)).frame(height: z(28))
      .background(Capsule().fill(Color.primary.opacity(on ? 0.13 : 0.045)))
      .contentShape(Capsule())
    }
    .buttonStyle(Press())
    .help(p.map { "\($0.title): \($0.hint)" } ?? "Everything on its way to main")
    .accessibilityLabel("\(title), \(n)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

private struct FinishRow: View {
  @ObservedObject var store: PRStore
  @ObservedObject var nav: Nav
  let pr: PR
  let pile: Pile
  let why: String
  let writer: AgentSession?
  @StateObject private var hover = Box(false)

  var body: some View {
    HStack(spacing: z(10)) {
      who
      VStack(alignment: .leading, spacing: z(3)) {
        Text(pr.title).font(.system(size: Zoom.s * 13.5, weight: .semibold)).lineLimit(1)
        HStack(spacing: z(6)) {
          Text((Repos.many ? Repos.short(pr.repo) + " " : "") + "#\(Repos.number(of: pr.id))").monospacedDigit()
          Text(why).lineLimit(1)
          ForEach(chips, id: \.self) { c in
            Text(c).font(.system(size: Zoom.s * 10.5, weight: .semibold)).padding(.horizontal, z(6)).frame(height: z(17))
              .background(Capsule().fill(Color.primary.opacity(0.07)))
          }
        }
        .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
      }
      Spacer(minLength: z(8))
      facts
      OpenButton(store: store, id: pr.id)
      action
    }
    .padding(.horizontal, z(12)).padding(.vertical, z(9))
    .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Color.primary.opacity(hover.v ? 0.06 : 0.035)))
    .contentShape(Rectangle())
    .onHover { hover.v = $0 }
    .onTapGesture { store.open(pr.id, tab: pile == .look ? .files : .talk) }
  }

  /// The numbers of a change, quiet at the right: whose it is when it is not yours, how big, how long since it moved.
  private var facts: some View {
    HStack(spacing: z(10)) {
      if pr.ask != nil, !pr.author.isEmpty { Text(pr.author).lineLimit(1).help("Opened by \(pr.author)") }
      if pr.plus + pr.minus > 0 {
        (Text("+\(pr.plus)").foregroundStyle(Status.approved.color.opacity(0.85)) + Text(" −\(pr.minus)").foregroundStyle(Status.blocked.color.opacity(0.85)))
          .help("\(pr.plus) lines added, \(pr.minus) removed")
      }
      if let t = pr.touched { Text(ago(t)).frame(minWidth: z(26), alignment: .trailing).help("Last change " + agoWords(t)) }
    }
    .font(.system(size: Zoom.s * 11.5, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary)
    .fixedSize().layoutPriority(-1)
  }

  @ViewBuilder private var who: some View {
    if let w = writer { AgentGlyph(kind: w.kind, size: z(22)).help("Written by \(w.kind.title)") }
    else if let k = AgentKind.named(pr.author), pr.ask != nil { AgentGlyph(kind: k, size: z(22)) }
    else { Circle().fill(pile.color.opacity(0.85)).frame(width: z(9), height: z(9)).frame(width: z(22)) }
  }

  /// At most two facts from the proof card: the ones that explain the pile.
  private var chips: [String] {
    guard let p = store.proof(pr.id) else { return [] }
    var out: [String] = []
    if let w = p.oneWay { out.append("no easy undo: \(w)") }
    if let f = p.flag { out.append(f) }
    if let c = p.facts.first(where: { $0.id == "checks" }), c.kind == .good { out.append(c.text) }
    let n = store.sentBack(pr.id)
    if n > 0 { out.append("round \(n) of \(Proof.rounds)") }
    return Array(out.prefix(2))
  }

  @ViewBuilder private var action: some View {
    switch pile {
    case .land:
      let look = MergeLook.of(store.merging[pr.id], oneWay: false)
      pill(look.short, look.color ?? Status.approved.color, filled: true) { store.merge(pr) }.disabled(look.busy)
    case .look:
      pill(pr.ask != nil ? "Review" : "Open", Ask.new.color, filled: false) { store.open(pr.id, tab: .files) }
    case .back:
      if pr.conflicting {
        pill("Fix conflicts", Status.blocked.color, filled: false) { store.fixConflicts(pr) }
          .disabled(store.relaying.contains(pr.id))
          .help(store.chats[pr.id] != nil || Writers.shared.byPR[pr.id] != nil ? "Sends the conflicts to the agent that wrote it" : "Settle the conflicts here")
      }
      // A review sends back the reviewer's words, which a failed check does not have: its output is on the page.
      else if pr.ciFailed && pr.status != .blocked { pill("See checks", Status.blocked.color, filled: false) { store.open(pr.id, tab: .checks) } }
      else { pill("Send back", Status.blocked.color, filled: false) { store.relay(pr) }.disabled(store.relaying.contains(pr.id)) }
    case .close:
      pill("Close", .gray, filled: false) { store.close(pr) }
    case .waiting:
      EmptyView()
    }
  }

  private func pill(_ t: String, _ c: Color, filled: Bool, _ go: @escaping () -> Void) -> some View {
    Button(action: go) {
      Text(t).font(.system(size: Zoom.s * 12, weight: .bold)).padding(.horizontal, z(12)).frame(height: z(26))
        .background(Capsule().fill(filled ? c : c.opacity(0.14)))
        .foregroundStyle(filled ? Color.white : c)
        .contentShape(Capsule())
    }
    .buttonStyle(Press())
  }
}

private struct LocalRow: View {
  @ObservedObject var store: PRStore
  @ObservedObject var local: LocalWorks
  let work: LocalWork

  var body: some View {
    HStack(spacing: z(10)) {
      Image(systemName: work.kind == .unchecked ? "exclamationmark.triangle.fill" : work.kind == .ready ? "arrow.up.circle.fill" : "pencil.circle")
        .font(.system(size: Zoom.s * 15)).foregroundStyle(work.kind == .unchecked ? Status.waiting.color : work.kind == .ready ? Status.approved.color : .secondary)
        .frame(width: z(22))
      VStack(alignment: .leading, spacing: z(3)) {
        Text(work.title.isEmpty ? work.branch : work.title).font(.system(size: Zoom.s * 13.5, weight: .semibold)).lineLimit(1)
        Text(line).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: z(8))
      switch work.kind {
      case .ready:
        Button { local.land(work, store: store) } label: {
          Text(local.landing.contains(work.id) ? "Landing" : "Land it").font(.system(size: Zoom.s * 12, weight: .bold))
            .padding(.horizontal, z(12)).frame(height: z(26)).background(Capsule().fill(Status.approved.color)).foregroundStyle(.white)
        }
        .buttonStyle(Press()).disabled(local.landing.contains(work.id))
        .help("Pushes the branch and opens its pull request with Perch's check. A clean one lands by itself once its checks pass")
      case .working:
        Text("Not committed yet").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary)
      case .unchecked:
        Button("Look") { openLink("https://github.com/\(work.repo)/commit/\(work.sha ?? "")") }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
          .font(.system(size: Zoom.s * 12, weight: .semibold))
      }
      Button { local.hide(work) } label: { Image(systemName: "xmark").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(.tertiary).frame(width: z(20), height: z(20)) }
        .buttonStyle(.plain).help("Hide")
    }
    .padding(.horizontal, z(12)).padding(.vertical, z(9))
    .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Color.primary.opacity(0.035)))
  }

  private var line: String {
    let repo = Repos.many ? Repos.short(work.repo) + ", " : ""
    switch work.kind {
    case .ready: return repo + "\(work.branch), \(work.ahead == 1 ? "1 commit" : "\(work.ahead) commits"), no pull request yet"
    case .working: return repo + "\(work.branch), \(work.dirty == 1 ? "1 file" : "\(work.dirty) files") changed"
    case .unchecked: return repo + "Went straight to \(work.branch)" + (work.at.map { " " + ago($0) + " ago" } ?? "") + ", with no pull request and no review"
    }
  }
}
