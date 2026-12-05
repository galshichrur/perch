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

  static func make(pr: PR, d: PRDetail, files: [DiffFile], chats: [Chat], sentBack: Int) -> Proof {
    var p = Proof()
    func add(_ id: String, _ kind: Kind, _ icon: String, _ text: String, _ go: Go? = nil) { p.facts.append(.init(id: id, kind: kind, icon: icon, text: text, go: go)) }

    // Checks: what ran on the newest commit, and whether the pull request changes how checks run.
    let ran = d.checks.filter { $0.rank != 3 }
    let failed = ran.filter { $0.rank == 0 }.count, running = ran.filter { $0.rank == 1 }.count
    if ran.isEmpty { add("checks", .info, "circle.dashed", "No checks ran") }
    else if failed > 0 { add("checks", .bad, "xmark.octagon.fill", failed == ran.count ? "\(count(failed, "check")) failed" : "\(failed) of \(ran.count) checks failed", .checks) }
    else if running > 0 { add("checks", .info, "clock", "\(count(running, "check")) still running", .checks) }
    else { add("checks", .good, "checkmark.circle.fill", ran.count == 1 ? "Its check passed" : "All \(ran.count) checks passed", .checks) }
    if let ci = files.first(where: { isCI($0.path) }) { add("ci", .warn, "gearshape.fill", "Changes how checks run, in \(name(ci.path))", .file(ci.path)) }

    // Tests: removed, skipped or weakened is what turns "the tests pass" into nothing.
    let tests = files.filter { isTest($0.path) }
    let code = files.filter { !isTest($0.path) && isCode($0.path) }
    if let gone = tests.first(where: { $0.note == "Deleted" }) {
      add("test-gone", .bad, "trash.fill", "Deletes a test file, \(name(gone.path))", .file(gone.path))
      p.flag = "Deletes a test"
    }
    if let skip = tests.first(where: { f in f.lines.contains { $0.kind == 1 && skips($0.text) } }) {
      add("test-skip", .warn, "forward.fill", "Skips a test in \(name(skip.path))", .file(skip.path))
      p.flag = p.flag ?? "Skips a test"
    }
    for f in tests where f.note != "Deleted" {
      let lost = f.lines.filter { $0.kind == 2 && asserts($0.text) }.count - f.lines.filter { $0.kind == 1 && asserts($0.text) }.count
      if lost >= 2 {
        add("test-weak", .warn, "minus.circle.fill", "Removes \(lost) checks from \(name(f.path))", .file(f.path))
        p.flag = p.flag ?? "Removes test checks"
        break
      }
    }
    if !tests.isEmpty, !p.facts.contains(where: { $0.id.hasPrefix("test-") }) {
      add("tests", .good, "checkmark.circle.fill", tests.count == 1 ? "Changes a test, \(name(tests[0].path))" : "Changes \(tests.count) test files", .file(tests[0].path))
    } else if tests.isEmpty, code.reduce(0, { $0 + $1.adds + $1.dels }) >= 30 {
      add("tests", .info, "questionmark.circle", "No test changed")
    }

    // Size and spread: the strongest sign of a pull request that is hard to review well.
    let lines = d.additions + d.deletions
    let folders = Set(files.map { ($0.path as NSString).deletingLastPathComponent }).count
    let spread = "\(count(files.isEmpty ? d.changedFiles : files.count, "file"))" + (folders > 1 ? " in \(folders) folders" : "")
    if lines > 800 || max(d.changedFiles, files.count) > 25 { add("size", .warn, "square.stack.3d.up.fill", "Large: \(lines.formatted()) lines, \(spread)") }
    else { add("size", .info, "square.stack.3d.up", "+\(d.additions) −\(d.deletions), \(spread)") }

    // Review: someone other than the author, and whether that someone is a person.
    let said = (d.reviewers ?? []).filter { $0.state != "REQUESTED" }
    let people = said.filter { !isBot($0.login) }
    if let no = said.first(where: { $0.state == "CHANGES_REQUESTED" }) { add("review", .bad, "arrow.uturn.backward.circle.fill", "\(no.login) asked for changes", .talk) }
    else if let yes = people.first(where: { $0.state == "APPROVED" }) { add("review", .good, "person.fill.checkmark", "Approved by \(yes.login)", .talk) }
    else if let bot = said.first(where: { $0.state == "APPROVED" }) { add("review", .info, "person.fill.questionmark", "Approved only by \(bot.login), a bot", .talk) }
    else if let any = said.first { add("review", .info, "text.bubble", "Reviewed by \(any.login), not approved yet", .talk) }
    else { add("review", .info, "person", "No review yet") }
    if sentBack > 0 { add("rounds", sentBack >= Proof.rounds ? .warn : .info, "arrow.triangle.2.circlepath", sentBack == 1 ? "Sent back to its chat once" : "Sent back to its chat \(sentBack) times") }

    // Evidence the agent left: its session, its chat, pictures of the change working.
    if let l = d.logs { add("logs", .info, "terminal", "The agent's session log", .link(l)) }
    if let c = chats.first { add("chat", .info, "bubble.left.fill", "Written in the chat \(c.title)", .chat) }
    if !pr.media.isEmpty || !pr.videos.isEmpty {
      add("pictures", .good, "photo.fill", pr.videos.isEmpty ? (pr.media.count == 1 ? "A picture of the change" : "\(pr.media.count) pictures of the change") : "A film of the change")
    } else if let ui = files.first(where: { isUI($0.path) }) {
      add("pictures", .info, "photo", "Changes the screen in \(name(ui.path)), with no picture", .file(ui.path))
    }

    // One-way doors: a revert cannot take these back, so a person looks first.
    let doors: [(String, (String) -> Bool)] = [("changes the database", isMigration), ("touches secrets", isSecret), ("changes the servers it runs on", isInfra),
                                               ("touches payments", isMoney), ("changes sign-in", isAuth)]
    for (why, test) in doors {
      guard let f = files.first(where: { test($0.path) }) else { continue }
      p.oneWay = why
      add("lane", .warn, "lock.fill", "Merge asks first: it \(why)", .file(f.path))
      break
    }
    if p.oneWay == nil {
      let gone = files.filter { $0.note == "Deleted" && !isTest($0.path) }
      if gone.count >= 3 { p.oneWay = "deletes \(gone.count) files"; add("lane", .warn, "lock.fill", "Merge asks first: it deletes \(gone.count) files", .file(gone[0].path)) }
    }

    p.facts.sort { ($0.kind, order($0.id)) < ($1.kind, order($1.id)) }
    return p
  }

  /// After this many trips back to its chat, a pull request comes back to you.
  static let rounds = 3

  private static let ids = ["lane", "checks", "ci", "test-gone", "test-skip", "test-weak", "tests", "review", "rounds", "size", "pictures", "logs", "chat"]
  private static func order(_ id: String) -> Int { ids.firstIndex(of: id) ?? ids.count }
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
    return l.hasSuffix("[bot]") || l.hasSuffix("-bot") || l.hasSuffix("bot") && l.count > 3
      || ["copilot", "coderabbitai", "greptile-apps", "claude", "codex", "cursor", "devin-ai-integration", "graphite-app"].contains(l)
  }
  /// An added line that turns a test off, in the common test frameworks.
  static func skips(_ line: String) -> Bool {
    line.range(of: #"(\.skip\(|\bx(it|describe|test)\(|\.only\(|@Disabled|@Ignore|XCTSkip|\.disabled\(|pytest\.mark\.skip|unittest\.skip|\bt\.Skip\(|#\[ignore\]|\bpending\()"#, options: .regularExpression) != nil
  }
  /// A line that checks something, in the common test frameworks.
  static func asserts(_ line: String) -> Bool {
    line.range(of: #"(\bassert|\bexpect\(|XCTAssert|#expect\(|#require\(|\.should\b|\bassertThat\()"#, options: .regularExpression) != nil
  }
}

// MARK: - The store's side

extension PRStore {
  /// How many times its reviews went back to its chat.
  func sentBack(_ id: Int) -> Int { relayed.keys.filter { $0.hasPrefix("\(id)|") && !$0.hasSuffix("|") }.count }

  /// The proof of an open pull request, once its page has been read. Worked out again only when what it reads changes.
  func proof(_ id: Int) -> Proof? {
    guard let d = details[id], let files = parsed[id]?.files, let pr = find(id) else { return nil }
    let chats = self.chats[id] ?? []
    let key = "\(d.stamp)|\(d.fetched.timeIntervalSince1970)|\(chats.count)|\(sentBack(id))|\(pr.media.count)"
    if let hit = ProofCache.shared.items[id], hit.key == key { return hit.proof }
    let p = Proof.make(pr: pr, d: d, files: files, chats: chats, sentBack: sentBack(id))
    ProofCache.shared.items[id] = (key, p)
    return p
  }
}

/// Not published: reading it never makes a view draw again.
@MainActor final class ProofCache {
  static let shared = ProofCache()
  var items: [Int: (key: String, proof: Proof)] = [:]
}

// MARK: - The card

/// The proof under the big button: one quiet line each, the worst first. A line that points somewhere opens it.
struct ProofCard: View {
  @ObservedObject var store: PRStore
  let id: Int
  let proof: Proof

  var body: some View {
    VStack(alignment: .leading, spacing: z(2)) {
      ForEach(proof.facts) { f in
        if let go = f.go {
          Button { open(go) } label: { line(f, link: true) }.buttonStyle(ProofLineStyle())
        } else {
          line(f, link: false).padding(.horizontal, z(8))
        }
      }
    }
    .padding(.vertical, z(6)).padding(.horizontal, z(4))
    .frame(maxWidth: z(520), alignment: .leading)
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Color.primary.opacity(0.045)))
  }

  private func line(_ f: Proof.Fact, link: Bool) -> some View {
    HStack(spacing: z(9)) {
      Image(systemName: f.icon).font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(color(f.kind)).frame(width: z(16))
      Text(f.text).font(.system(size: Zoom.s * 13)).foregroundStyle(f.kind == .info ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: z(6))
      if link { Image(systemName: "chevron.right").font(.system(size: Zoom.s * 9, weight: .semibold)).foregroundStyle(.tertiary) }
    }
    .frame(height: z(26))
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
    case .checks: store.open(id, tab: .checks)
    case .talk: store.open(id, tab: .talk)
    case .file(let path): store.open(id, focus: path, tab: .files)
    case .link(let url): openLink(url)
    case .chat: if let c = store.chats[id]?.first { T3.open(c) }
    }
  }
}

private struct ProofLineStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration) }
  private struct Inner: View {
    let configuration: Configuration
    @StateObject private var hover = Box(false)
    var body: some View {
      configuration.label.padding(.horizontal, z(8))
        .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.09 : hover.v ? 0.055 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.v = $0 }
    }
  }
}
