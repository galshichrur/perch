// What a pull request can show for itself, read from GitHub and its diff, with no AI. An agent's own words say
// "tests pass". This says which checks ran, whether a test was skipped or weakened to get there, who else read it,
// and whether the change is one a revert cannot take back.
import SwiftUI

struct Proof: Equatable {
  enum Kind: Int, Comparable { case bad, warn, good, info; static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue } }
  enum Go: Equatable { case checks, file(String), talk, link(String), chat }
  struct Fact: Identifiable, Equatable {
    var id: String
    var kind: Kind
    var icon: String
    var text: String
    var go: Go? = nil
  }

  var facts: [Fact] = []
  /// Why a revert might not undo it, when that is so. Such a pull request never merges in one click.
  var oneWay: String?
  /// The one short warning a row of the list carries: a test removed, skipped or weakened.
  var flag: String?

  // MARK: Reading a pull request

  /// What the diff alone can show, with no GitHub: a change to how checks run, tests removed, skipped or weakened,
  /// and the one-way doors. The pull request's page uses it, and so does an agent asking Perch before it opens one.
  static func fromDiff(_ files: [DiffFile], more: [String] = []) -> Proof {
    var p = Proof()
    func add(_ id: String, _ kind: Kind, _ icon: String, _ text: String, _ go: Go? = nil) { p.facts.append(.init(id: id, kind: kind, icon: icon, text: text, go: go)) }
    if let ci = files.first(where: { isCI($0.path) }) { add("ci", .warn, "gearshape.fill", "Changes how checks run, in \(name(ci.path))", .file(ci.path)) }

    // Tests: removed, skipped or weakened is what turns "the tests pass" into nothing.
    let tests = files.filter { isTest($0.path) }
    let code = files.filter { !isTest($0.path) && isCode($0.path) }
    func warn(_ id: String, _ kind: Kind, _ icon: String, _ text: String, _ path: String, flag: String) {
      add(id + "|" + path, kind, icon, text, .file(path))  // one line per file, each with its own id
      p.flag = p.flag ?? flag
    }
    if let gone = tests.first(where: { $0.note == "Deleted" }) {
      warn("test-gone", .bad, "trash.fill", "Deletes a test file, \(name(gone.path))", gone.path, flag: "Deletes a test")
    }
    for f in tests where f.note != "Deleted" {
      func net(_ match: (String) -> Bool) -> Int { f.lines.filter { $0.kind == 2 && match($0.text) }.count - f.lines.filter { $0.kind == 1 && match($0.text) }.count }
      if f.lines.contains(where: { $0.kind == 1 && skips($0.text) }) {
        warn("test-skip", .warn, "forward.fill", "Skips a test in \(name(f.path))", f.path, flag: "Skips a test")
      } else if net(declares) > 0 {
        let n = net(declares)
        warn("test-gone", .warn, "minus.circle.fill", n == 1 ? "Removes a test from \(name(f.path))" : "Removes \(n) tests from \(name(f.path))", f.path, flag: "Removes a test")
      } else if f.lines.contains(where: { $0.kind == 1 && alwaysPasses($0.text) }) {
        warn("test-weak", .warn, "minus.circle.fill", "Adds a check that always passes, in \(name(f.path))", f.path, flag: "A check that always passes")
      } else if net(asserts) >= 2 {
        warn("test-weak", .warn, "minus.circle.fill", "Removes \(net(asserts)) checks from \(name(f.path))", f.path, flag: "Removes test checks")
      }
    }
    // A changed test file says nothing about whether coverage got better, so it is a fact, not a pass.
    if !tests.isEmpty, !p.facts.contains(where: { $0.id.hasPrefix("test-") }) {
      add("tests", .info, "testtube.2", tests.count == 1 ? "Changes a test, \(name(tests[0].path))" : "Changes \(tests.count) test files", .file(tests[0].path))
    } else if tests.isEmpty, code.reduce(0, { $0 + $1.adds + $1.dels }) >= 30 {
      add("tests", .info, "questionmark.circle", "No test changed")
    }

    // One-way doors: a revert cannot take these back, so a person looks first.
    let doors: [(String, (String) -> Bool)] = [("changes the database", isMigration), ("touches secrets", isSecret), ("changes the servers it runs on", isInfra),
                                               ("touches payments", isMoney), ("changes sign-in", isAuth)]
    let paths = files.map(\.path) + more
    for (why, test) in doors {
      guard let path = paths.first(where: test) else { continue }
      p.oneWay = why
      add("lane", .warn, "lock.fill", "Merge asks first: it \(why)", .file(path))
      break
    }
    if p.oneWay == nil {
      let gone = files.filter { $0.note == "Deleted" }
      if gone.count >= 3 { p.oneWay = "deletes \(gone.count) files"; add("lane", .warn, "lock.fill", "Merge asks first: it deletes \(gone.count) files", .file(gone[0].path)) }
    }

    return p
  }

  static func make(pr: PR, d: PRDetail, files: [DiffFile], chats: [Chat], writer: AgentSession? = nil, sentBack: Int) -> Proof {
    // GitHub's own file list counts too, so a diff too large to send still shows a migration.
    var p = fromDiff(files, more: d.viewed?.keys.sorted() ?? [])
    func add(_ id: String, _ kind: Kind, _ icon: String, _ text: String, _ go: Go? = nil) { p.facts.append(.init(id: id, kind: kind, icon: icon, text: text, go: go)) }

    // Checks: what ran on the newest commit, and whether the pull request changes how checks run.
    // Neutral is a finished check that did not fail. Skipped and stale ones did not run.
    let ran = d.checks.filter { $0.state != "SKIPPED" && $0.state != "STALE" }
    let failed = ran.filter { $0.rank == 0 }.count, running = ran.filter { $0.rank == 1 }.count
    if d.checks.isEmpty { add("checks", .info, "circle.dashed", "No checks ran") }
    else if ran.isEmpty { add("checks", .info, "circle.dashed", "Every check was skipped", .checks) }
    else if failed > 0 { add("checks", .bad, "xmark.octagon.fill", failed == ran.count ? "\(count(failed, "check")) failed" : "\(failed) of \(ran.count) checks failed", .checks) }
    else if running > 0 { add("checks", .info, "clock", "\(count(running, "check")) still running", .checks) }
    // GitHub hands over the first 100. With that many, more may exist that were not read.
    else if d.checks.count >= GitHub.checksRead { add("checks", .info, "checkmark.circle", "The first \(GitHub.checksRead) checks passed, more were not read", .checks) }
    else { add("checks", .good, "checkmark.circle.fill", ran.count == 1 ? "Its check passed" : "All \(ran.count) checks passed", .checks) }

    // Size and spread: the strongest sign of a pull request that is hard to review well.
    let lines = d.additions + d.deletions
    let folders = Set(files.map { ($0.path as NSString).deletingLastPathComponent }).count
    let spread = "\(count(files.isEmpty ? d.changedFiles : files.count, "file"))" + (folders > 1 ? " in \(folders) folders" : "")
    if lines > 800 || max(d.changedFiles, files.count) > 25 { add("size", .warn, "square.stack.3d.up.fill", "Large: \(lines.formatted()) lines, \(spread)") }
    else { add("size", .info, "square.stack.3d.up", "+\(d.additions) −\(d.deletions), \(spread)") }

    // Review: what each person other than the author said last, read from the reviews they sent. Being asked to
    // look again does not undo what they already said.
    var said: [String: String] = [:]
    for e in d.events where e.review && e.author.lowercased() != d.author.lowercased() {
      if e.state != "COMMENTED" || said[e.author] == nil { said[e.author] = e.state }
    }
    let people = said.filter { !isBot($0.key) }
    if let no = said.first(where: { $0.value == "CHANGES_REQUESTED" }) { add("review", .bad, "arrow.uturn.backward.circle.fill", "\(no.key) asked for changes", .talk) }
    else if let yes = people.first(where: { $0.value == "APPROVED" }) { add("review", .good, "person.fill.checkmark", "Approved by \(yes.key)", .talk) }
    else if let bot = said.first(where: { $0.value == "APPROVED" }) { add("review", .info, "person.fill.questionmark", "Approved only by \(bot.key), a bot", .talk) }
    else if let any = said.first { add("review", .info, "text.bubble", "Reviewed by \(any.key), not approved yet", .talk) }
    else if let asked = d.reviewers?.first(where: { $0.state == "REQUESTED" }) { add("review", .info, "person", "Waiting for \(asked.login) to review") }
    else { add("review", .info, "person", "No review yet") }
    if sentBack > 0 { add("rounds", sentBack >= Proof.rounds ? .warn : .info, "arrow.triangle.2.circlepath", sentBack == 1 ? "Sent back to its agent once" : "Sent back to its agent \(sentBack) times") }

    // Evidence the agent left: its session, its chat, pictures of the change working.
    if let l = d.logs { add("logs", .info, "terminal", "The agent's session log", .link(l)) }
    if let w = writer { add("chat", .info, "terminal.fill", w.title.isEmpty ? "Written by \(w.kind.title)" : "Written by \(w.kind.title): \(w.title)") }
    else if let c = chats.first { add("chat", .info, "bubble.left.fill", "Written in the chat \(c.title)", .chat) }
    if !pr.media.isEmpty || !pr.videos.isEmpty {
      add("pictures", .good, "photo.fill", pr.videos.isEmpty ? (pr.media.count == 1 ? "A picture of the change" : "\(pr.media.count) pictures of the change") : "A film of the change")
    } else if let ui = files.first(where: { isUI($0.path) }) {
      add("pictures", .info, "photo", "Changes the screen in \(name(ui.path)), with no picture", .file(ui.path))
    }

    p.facts.sort { ($0.kind, order($0.id)) < ($1.kind, order($1.id)) }
    return p
  }

  /// After this many trips back to its chat, a pull request comes back to you.
  static let rounds = 3

  private static let ids = ["lane", "checks", "ci", "test-gone", "test-skip", "test-weak", "tests", "review", "rounds", "size", "pictures", "logs", "chat"]
  private static func order(_ id: String) -> Int { ids.firstIndex(of: String(id.split(separator: "|").first ?? "")) ?? ids.count }
  private static func count(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }
  private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

  // MARK: What a path is

  static func isTest(_ path: String) -> Bool {
    let p = "/" + path.lowercased(), file = name(p)
    return ["/test/", "/tests/", "/__tests__/", "/spec/", "/specs/", "/e2e/", "/testing/"].contains { p.contains($0) }
      || file.contains(".test.") || file.contains(".spec.") || file.contains("_test.") || file.hasPrefix("test_")
      || file.hasSuffix("tests.swift") || file.hasSuffix("test.swift") || file.hasSuffix("test.kt") || file.hasSuffix("test.java") || file.hasSuffix("_spec.rb")
  }
  static func isCode(_ path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    return ["swift", "ts", "tsx", "js", "jsx", "mjs", "py", "go", "rs", "rb", "java", "kt", "c", "cc", "cpp", "h", "m", "cs", "php", "vue", "svelte", "ex", "exs", "scala", "dart"].contains(ext)
  }
  static func isUI(_ path: String) -> Bool {
    let p = path.lowercased(), ext = (p as NSString).pathExtension
    if isTest(path) { return false }
    if ["tsx", "jsx", "vue", "svelte", "css", "scss", "html"].contains(ext) { return true }
    return ext == "swift" && (name(path).hasSuffix("View.swift") || name(path).hasSuffix("Views.swift"))
  }
  static func isCI(_ path: String) -> Bool {
    let p = path.lowercased()
    return p.hasPrefix(".github/workflows/") || p.hasPrefix(".circleci/") || p == ".gitlab-ci.yml" || p.hasPrefix(".buildkite/") || p == "jenkinsfile" || p.hasSuffix("/jenkinsfile")
  }
  static func isMigration(_ path: String) -> Bool {
    let p = "/" + path.lowercased()
    return p.contains("/migrations/") || p.contains("/migrate/") || p.contains("/alembic/versions/") || p.hasSuffix("schema.prisma") || p.hasSuffix("/schema.rb") || p.hasSuffix("structure.sql")
  }
  static func isSecret(_ path: String) -> Bool {
    let f = name(path.lowercased())
    if f.hasSuffix(".example") || f.hasSuffix(".sample") || f.hasSuffix(".template") { return false }
    return f == ".env" || f.hasPrefix(".env.") || f.hasSuffix(".pem") || f.hasSuffix(".key") || f.hasSuffix(".p12") || f.contains("secret") || f.contains("credential")
  }
  static func isInfra(_ path: String) -> Bool {
    let p = "/" + path.lowercased(), f = name(p)
    return p.hasSuffix(".tf") || p.hasSuffix(".tfvars") || p.contains("/terraform/") || p.contains("/infra/") || p.contains("/k8s/") || p.contains("/helm/")
      || p.contains("/kubernetes/") || f == "dockerfile" || f.hasPrefix("docker-compose") || f == "fly.toml" || f == "vercel.json" || f == "netlify.toml"
  }
  static func isMoney(_ path: String) -> Bool {
    let p = path.lowercased()
    return ["billing", "payment", "stripe", "checkout", "subscription"].contains { p.contains($0) } && !isTest(path)
  }
  static func isAuth(_ path: String) -> Bool {
    let p = "/" + path.lowercased()
    return (p.contains("/auth/") || p.contains("/auth.") || p.contains("/authentication/") || p.contains("/permissions/") || p.contains("/oauth/")) && !isTest(path)
  }
  static func isBot(_ login: String) -> Bool {
    let l = login.lowercased()
    return l.hasSuffix("[bot]") || l.hasSuffix("-bot")
      || ["copilot", "coderabbitai", "greptile-apps", "claude", "codex", "cursor", "devin-ai-integration", "graphite-app"].contains(l)
  }
  private static func re(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
  private static let skipsRe = re(#"(\.skip\(|\bx(it|describe|test)\(|\.only\(|@Disabled|@Ignore|XCTSkip|\.disabled\(|pytest\.mark\.skip|unittest\.skip|\bt\.Skip\(|#\[ignore\]|\bpending\()"#)
  private static let declaresRe = re(#"(\bfunc test\w*\(|@Test\b|^\s*(it|test)\(|\bdef test_\w*\(|\bfn test_\w*\(|\bfunc Test\w*\()"#)
  private static let alwaysPassesRe = re(#"(XCTAssertTrue\(true\)|XCTAssert\(true\)|#expect\(true\)|expect\(true\)\.toBe\(true\)|assert True\b|assert\(true\)|assertTrue\(true\))"#)
  private static let assertsRe = re(#"(\bassert|\bexpect\(|XCTAssert|#expect\(|#require\(|\.should\b|\bassertThat\()"#)

  @inline(__always) private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
    r.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
  }

  /// An added line that turns a test off, in the common test frameworks.
  static func skips(_ line: String) -> Bool { matches(skipsRe, line) }
  /// A line that starts a test, in the common test frameworks.
  static func declares(_ line: String) -> Bool { matches(declaresRe, line) }
  /// A check written so it cannot fail.
  static func alwaysPasses(_ line: String) -> Bool { matches(alwaysPassesRe, line) }
  /// A line that checks something, in the common test frameworks.
  static func asserts(_ line: String) -> Bool { matches(assertsRe, line) }
}

// MARK: - The store's side

extension PRStore {
  /// How many times its reviews went back to its chat.
  func sentBack(_ id: Int) -> Int { relayed.keys.filter { $0.hasPrefix("\(id)|") && !$0.hasSuffix("|") }.count }

  /// The proof of an open pull request, once its page has been read. Worked out again only when what it reads changes.
  func proof(_ id: Int) -> Proof? {
    guard let d = details[id], let files = parsed[id]?.files, let pr = find(id) else { return nil }
    let chats = self.chats[id] ?? []
    let writer = Writers.shared.byPR[id]
    let key = "\(d.stamp)|\(d.fetched.timeIntervalSince1970)|\(chats.count)|\(writer?.id ?? "")|\(sentBack(id))|\(pr.media.count)"
    if let hit = ProofCache.shared.items[id], hit.key == key { return hit.proof }
    let p = Proof.make(pr: pr, d: d, files: files, chats: chats, writer: writer, sentBack: sentBack(id))
    ProofCache.shared.put(id, key: key, proof: p)
    return p
  }
}

/// Not published: reading it never makes a view draw again. Bounded at 64 entries.
@MainActor final class ProofCache {
  static let shared = ProofCache()
  var items: [Int: (key: String, proof: Proof)] = [:]
  private var order: [Int] = []
  func put(_ id: Int, key: String, proof: Proof) {
    items[id] = (key, proof)
    order.removeAll { $0 == id }
    order.append(id)
    while order.count > 64 {
      let old = order.removeFirst()
      items[old] = nil
    }
  }
}

// MARK: - The card

/// Where a pull request stands, each thing said once. Three tiles: the checks, the review, the comments. Under them,
/// as chips, the few other things worth knowing before a merge, the worst first. A tile or a chip opens what it names.
struct Vitals: View {
  @ObservedObject var store: PRStore
  let pr: PR
  let d: PRDetail?
  var p: Parsed? = nil
  let proof: Proof?
  /// The guide already says how large the change is.
  var hasGuide = false

  var body: some View {
    VStack(alignment: .leading, spacing: z(10)) {
      HStack(spacing: z(10)) { checks; review; comments }
      let rest = chips
      if !rest.isEmpty {
        Flow(gap: z(6)) {
          ForEach(rest) { f in
            if let go = f.go { Button { open(go) } label: { chip(f, link: true) }.buttonStyle(Press()) } else { chip(f, link: false) }
          }
        }
      }
    }
  }

  // MARK: The tiles

  private var checks: some View {
    let total: Int, failed: Int, running: Int, skipped: Bool
    if let d {
      // Neutral is a finished check that did not fail. Skipped and stale ones did not run.
      let ran = d.checks.filter { $0.state != "SKIPPED" && $0.state != "STALE" }
      total = ran.count; failed = ran.filter { $0.rank == 0 }.count; running = ran.filter { $0.rank == 1 }.count
      skipped = ran.isEmpty && !d.checks.isEmpty
    } else {
      failed = pr.checksFailed; running = pr.checksRunning; total = pr.checksPassed + failed + running; skipped = false
    }
    let text = skipped ? "All skipped" : total == 0 ? "None ran" : failed > 0 ? (failed == total ? "\(failed) failed" : "\(failed) of \(total) failed")
      : running > 0 ? "\(running) of \(total) running" : total == 1 ? "Passed" : "All \(total) passed"
    let kind: Proof.Kind = total == 0 ? .info : failed > 0 ? .bad : running > 0 ? .info : .good
    let icon = total == 0 ? "circle.dashed" : failed > 0 ? "xmark" : running > 0 ? "clock" : "checkmark"
    return tile("Checks", text, kind) { badge(icon, kind) } go: { store.open(pr.id, tab: .checks) }
  }

  private var review: some View {
    let people = (d?.reviewers).flatMap { $0.isEmpty ? nil : $0 } ?? pr.reviewers
    let yes = people.filter { $0.state == "APPROVED" }, no = people.filter { $0.state == "CHANGES_REQUESTED" }
    let asked = people.filter { $0.state == "REQUESTED" }
    var text: String, kind: Proof.Kind, icon = "person"
    // The proof read every review sent, so it knows a bot's yes from a person's.
    if let f = proof?.facts.first(where: { $0.id == "review" }) {
      text = f.text.replacingOccurrences(of: " to review", with: ""); kind = f.kind; icon = f.icon
      // A tile is narrow: the long ones are said shorter.
      if text.hasSuffix(", not approved yet") { text = "Not approved yet" } else if text.hasSuffix(" asked for changes"), !people.isEmpty { text = "Changes requested" } else if text.hasSuffix(", a bot") { text = "Only a bot approved" }
      if yes.count > 1, kind == .good { text = yes.count == people.count ? "All \(yes.count) approved" : "\(yes.count) of \(people.count) approved" }
    } else if !no.isEmpty { text = "Changes requested"; kind = .bad }
    else if !yes.isEmpty { text = yes.count == 1 ? "Approved by \(yes[0].login)" : "\(yes.count) of \(people.count) approved"; kind = .good }
    else if let a = asked.first { text = asked.count == 1 ? "Waiting for \(a.login)" : "Waiting for \(asked.count) people"; kind = .info }
    else { text = "No review yet"; kind = .info }
    return tile("Review", text, kind) {
      if people.isEmpty { badge(icon, kind) } else { ReviewerFaces(people: people) }
    } go: { store.open(pr.id, tab: .talk) }
  }

  private var comments: some View {
    let open: Int, done: Int, said: Int
    if let p {
      open = p.unresolvedThreads; done = p.totalThreads - open; said = p.commentCount
    } else {
      let threads = d?.events.flatMap(\.threads) ?? []
      open = d == nil ? pr.unresolved : threads.filter { !$0.resolved }.count
      done = d == nil ? 0 : threads.count - open
      said = d.map { $0.events.filter { !$0.body.isEmpty }.count + threads.reduce(0) { $0 + $1.notes.count } } ?? pr.comments
    }
    let text = open > 0 ? "\(open) to resolve" : done > 0 ? "All resolved" : said == 0 ? "None yet" : said == 1 ? "1 comment" : "\(said) comments"
    let kind: Proof.Kind = open > 0 ? .warn : done > 0 ? .good : .info
    return tile("Comments", text, kind) { badge(open > 0 ? "bubble.left.fill" : done > 0 ? "checkmark" : "bubble.left", kind) } go: { store.open(pr.id, tab: .talk) }
  }

  private func tile<Mark: View>(_ label: String, _ text: String, _ kind: Proof.Kind, @ViewBuilder mark: () -> Mark, go: @escaping () -> Void) -> some View {
    Button { Feel.play(.step); go() } label: {
      VStack(alignment: .leading, spacing: z(7)) {
        HStack(spacing: z(6)) {
          Text(label).font(.system(size: Zoom.s * 11.5, weight: .medium)).foregroundStyle(.secondary)
          Spacer(minLength: 0)
          mark()
        }
        .frame(height: z(22))
        Text(text).font(.system(size: Zoom.s * 15, weight: .semibold).monospacedDigit())
          .foregroundStyle(kind == .bad || kind == .warn ? color(kind) : Color.primary).lineLimit(1).minimumScaleFactor(0.75)
          .frame(height: z(20), alignment: .leading)
      }
      .padding(.horizontal, z(14)).padding(.vertical, z(12))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(VitalStyle())
    .accessibilityLabel(label + ": " + text)
  }

  /// A tile's mark: the state as one round sign, in the state's color.
  private func badge(_ icon: String, _ kind: Proof.Kind) -> some View {
    Image(systemName: icon).font(.system(size: Zoom.s * 10.5, weight: .bold)).foregroundStyle(kind == .info ? Color.secondary : Color.white)
      .frame(width: z(22), height: z(22))
      .background(Circle().fill(kind == .info ? Color.primary.opacity(0.09) : color(kind)))
  }

  // MARK: The chips

  /// What the tiles and the top of the page do not already say.
  private var chips: [Proof.Fact] {
    (proof?.facts ?? []).filter { f in
      if f.id == "checks" || f.id == "review" { return false }
      if f.id == "size" { return f.kind == .warn && !hasGuide }
      return true
    }
  }

  private func chip(_ f: Proof.Fact, link: Bool) -> some View {
    let loud = f.kind == .bad || f.kind == .warn
    return HStack(spacing: z(6)) {
      Image(systemName: f.icon).font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(color(f.kind))
      Text(f.text).font(.system(size: Zoom.s * 12, weight: loud ? .semibold : .medium)).foregroundStyle(loud ? .primary : .secondary)
        .lineLimit(1).truncationMode(.middle)
      if link { Image(systemName: "chevron.right").font(.system(size: Zoom.s * 7.5, weight: .bold)).foregroundStyle(.tertiary) }
    }
    .padding(.horizontal, z(10)).frame(height: z(26))
    .background(Capsule().fill(loud ? color(f.kind).opacity(0.14) : Color.primary.opacity(0.055)))
    .contentShape(Capsule())
  }

  private func color(_ k: Proof.Kind) -> Color {
    switch k {
    case .bad: return Status.blocked.color
    case .warn: return Status.waiting.color
    case .good: return Status.approved.color
    case .info: return .secondary
    }
  }

  private func open(_ go: Proof.Go) {
    Feel.play(.step)
    switch go {
    case .checks: store.open(pr.id, tab: .checks)
    case .talk: store.open(pr.id, tab: .talk)
    case .file(let path): store.open(pr.id, focus: path, tab: .files)
    case .link(let url): openLink(url)
    case .chat: if let c = store.chats[pr.id]?.first { T3.open(c) }
    }
  }
}

private struct VitalStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration) }
  private struct Inner: View {
    let configuration: Configuration
    @StateObject private var hover = Box(false)
    var body: some View {
      configuration.label
        .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.1 : hover.v ? 0.075 : 0.045)))
        .contentShape(Rectangle())
        .onHover { hover.v = $0 }
    }
  }
}

/// Lays its views in a row and starts a new row when the next one does not fit.
struct Flow: Layout {
  var gap: CGFloat = 6

  private func rows(_ width: CGFloat, _ subviews: Subviews) -> (spots: [CGRect], size: CGSize) {
    var spots: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, wide: CGFloat = 0
    for v in subviews {
      var s = v.sizeThatFits(.unspecified)
      if s.width > width { s = v.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
      if x > 0, x + s.width > width { x = 0; y += rowH + gap; rowH = 0 }
      spots.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
      x += s.width + gap; rowH = max(rowH, s.height); wide = max(wide, x - gap)
    }
    return (spots, CGSize(width: wide, height: y + rowH))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    rows(proposal.width ?? .greatestFiniteMagnitude, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (v, r) in zip(subviews, rows(bounds.width, subviews).spots) {
      v.place(at: CGPoint(x: bounds.minX + r.minX, y: bounds.minY + r.minY), proposal: ProposedViewSize(r.size))
    }
  }
}

/// How a Merge button looks in each of its moments, the same on every screen: ready, asking first (a lock),
/// counting down (a press keeps it open), or busy.
struct MergeLook {
  let title: String
  let icon: String?
  let color: Color?
  let busy: Bool
  let help: String
  /// For the buttons with no icon: the lock becomes "Merge…", the way a menu says a question comes next.
  var short: String { icon == "lock.fill" ? "Merge…" : title }

  static func of(_ step: MergeStep?, oneWay: Bool) -> MergeLook {
    if let step, step.undo { return MergeLook(title: step.title, icon: "arrow.uturn.backward", color: nil, busy: false, help: "Keep it open") }
    if let step { return MergeLook(title: step.title, icon: nil, color: Status.approved.color, busy: true, help: step.title) }
    if oneWay { return MergeLook(title: "Merge", icon: "lock.fill", color: Status.approved.color, busy: false, help: "Asks first: a revert may not undo this one") }
    return MergeLook(title: "Merge", icon: "arrow.triangle.merge", color: Status.approved.color, busy: false, help: "Squash and merge into main")
  }
}
