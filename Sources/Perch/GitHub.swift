// Everything about one pull request, read ahead of time so that opening it costs no network.
//
// Why it is fast: the wait in a pull request page is GitHub's answer, not the drawing. So the app asks
// before anyone clicks. Each time the list is read, every pull request that changed since its saved copy is
// fetched in the background, parsed off the main thread, kept in memory and written to disk. A click then
// only swaps a view over data that is already parsed.
import AppKit
import Foundation

struct PRDetail: Codable, Equatable {
  var number: Int
  var nodeId: String
  var title: String
  var url: String
  var state: String  // OPEN, CLOSED, MERGED
  var isDraft: Bool
  var body: String
  var author: String
  var createdAt: Date
  var stamp: String  // what the list said about this pull request when the copy was made
  var additions: Int
  var deletions: Int
  var changedFiles: Int
  var head: String
  var base: String
  var commitCount: Int
  var commits: [Commit]
  var checks: [Check]
  var events: [Event]
  var diff: String?
  var diffNote: String?
  var fetched: Date
  /// Added later, so a copy saved by an older Perch still reads: all of them may be missing.
  var headOid: String?
  /// Each file's "Viewed" box on GitHub: VIEWED, UNVIEWED, or DISMISSED (changed since it was viewed).
  var viewed: [String: String]?
  /// The commit your newest review was about. What came after it is "since your review".
  var myLastOid: String?
  var myLastAt: Date?
  var reviewers: [Reviewer]?
  /// The agent's session log, when its commits link one (an `Agent-Logs-Url:` line, as GitHub's own agent writes).
  var logs: String?

  struct Reviewer: Codable, Equatable, Identifiable {
    var login: String
    var avatar: String
    var state: String  // APPROVED, CHANGES_REQUESTED, COMMENTED, REQUESTED
    var id: String { login }
  }

  struct Commit: Codable, Equatable, Identifiable {
    var id: String
    var message: String
    var author: String
    var at: Date
    var state: String
  }
  struct Check: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var state: String
    var url: String
    var seconds: Int?
    /// 0 failed, 1 running, 2 passed, 3 skipped.
    var rank: Int {
      switch state {
      case "FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE": return 0
      case "SUCCESS": return 2
      case "SKIPPED", "NEUTRAL", "STALE": return 3
      default: return 1
      }
    }
  }
  /// One comment or one review, in the order they were written.
  struct Event: Codable, Equatable, Identifiable {
    var id: String
    var review: Bool
    var author: String
    var state: String
    var body: String
    var at: Date
    var key: String  // the timestamp as GitHub wrote it. The list's review dots use the same one.
    var threads: [Thread]
  }
  /// Comments on one place in the code.
  struct Thread: Codable, Equatable, Identifiable {
    var id: String
    var path: String
    var line: Int?
    var resolved: Bool
    var outdated: Bool
    var hunk: String
    var notes: [Note]
    var side: String?   // RIGHT: the new file, LEFT: the old one
    var start: Int?     // the first line, when it is about several
  }
  struct Note: Codable, Equatable, Identifiable {
    var id: String
    var author: String
    var body: String
    var at: Date
  }
}

/// A pull request's text and diff, already cut into what the views draw.
struct Parsed: @unchecked Sendable {
  var body: [MDBlock] = []
  var events: [String: [MDBlock]] = [:]
  var notes: [String: [MDBlock]] = [:]
  var files: [DiffFile] = []
  /// Precomputed once off-main-thread so DetailView.body / MergeBoard / Files tab do O(1) lookups.
  var pictureURLs: [String] = []
  var threadsByFile: [String: [PRDetail.Thread]] = [:]
  var threadCountsByFile: [String: Int] = [:]
  var passedChecks: Int = 0
  var failedChecks: Int = 0
  var runningChecks: Int = 0
  var unresolvedThreads: Int = 0
  var totalThreads: Int = 0
  var commentCount: Int = 0
  /// First few unfolded files pre-cut into unified `Drawn` blocks off-main-thread for instant Files tab open.
  var initialDrawn: [String: Drawn] = [:]

  static func make(_ d: PRDetail) -> Parsed {
    var p = Parsed()
    p.body = Markdown.parse(d.body)
    var urls: [String] = []
    for b in p.body { if case .image(let u, _) = b.kind { urls.append(u) } }
    var byFile: [String: [PRDetail.Thread]] = [:]
    var countsByFile: [String: Int] = [:]
    var totalT = 0, unresolvedT = 0, comments = 0
    for e in d.events {
      if !e.body.isEmpty { comments += 1 }
      let eb = Markdown.parse(e.body)
      p.events[e.id] = eb
      for b in eb { if case .image(let u, _) = b.kind { urls.append(u) } }
      for t in e.threads {
        totalT += 1
        if !t.resolved { unresolvedT += 1 }
        comments += t.notes.count
        if !t.outdated {
          byFile[t.path, default: []].append(t)
          countsByFile[t.path, default: 0] += t.notes.count
        }
        for n in t.notes { p.notes[n.id] = Markdown.parse(n.body) }
      }
    }
    p.pictureURLs = urls
    p.threadsByFile = byFile
    p.threadCountsByFile = countsByFile
    p.totalThreads = totalT
    p.unresolvedThreads = unresolvedT
    p.commentCount = comments
    for c in d.checks {
      switch c.rank {
      case 0: p.failedChecks += 1
      case 1: p.runningChecks += 1
      case 2: p.passedChecks += 1
      default: break
      }
    }
    p.files = DiffFile.parse(d.diff ?? "")
    var prebuilt = 0
    for f in p.files where !f.folded {
      p.initialDrawn[f.path] = Drawn.make(file: f, text: nil, shown: [:])
      prebuilt += 1
      if prebuilt >= 64 { break }
    }
    return p
  }
}

enum DetailTab: String, CaseIterable { case talk = "Conversation", commits = "Commits", checks = "Checks", files = "Files" }

/// Which pull request is open in the window, and where to land in it.
struct Opened: Equatable {
  var id: Int
  var focus: String?  // a review's key: scroll to it
  var tab: DetailTab = .talk
}

enum GitHub {
  nonisolated(unsafe) private static var token: String?
  /// Base API URL. Honors `GITHUB_API_URL` when set (e.g. GitHub Enterprise or local test server).
  static let apiBase: String = {
    let raw = ProcessInfo.processInfo.environment["GITHUB_API_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if raw.isEmpty { return "https://api.github.com" }
    return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
  }()
  static let session: URLSession = {
    let c = URLSessionConfiguration.default
    c.httpMaximumConnectionsPerHost = 6
    c.timeoutIntervalForRequest = 30
    return URLSession(configuration: c)
  }()

  /// Reads oauth_token from `~/.config/gh/hosts.yml` directly without spawning `gh auth token`.
  private static func tokenFromHostsFile() -> String? {
    let cfg = ProcessInfo.processInfo.environment["GH_CONFIG_DIR"] ?? (NSHomeDirectory() + "/.config/gh")
    guard let text = try? String(contentsOfFile: cfg + "/hosts.yml", encoding: .utf8) else { return nil }
    var inGitHub = false
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if !line.hasPrefix(" ") && !line.hasPrefix("\t") {
        inGitHub = line.hasPrefix("github.com:")
        continue
      }
      if inGitHub {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("oauth_token:") {
          let tok = trimmed.dropFirst("oauth_token:".count).trimmingCharacters(in: .whitespacesAndNewlines)
          if !tok.isEmpty { return tok }
        }
      }
    }
    return nil
  }

  /// The token the GitHub CLI already holds. Checks env & hosts.yml first to avoid a subprocess fork.
  static func auth(fresh: Bool = false) async -> String {
    if !fresh, let token { return token }
    let env = ProcessInfo.processInfo.environment
    if let t = (env["GH_TOKEN"] ?? env["GITHUB_TOKEN"])?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
      token = t; return t
    }
    if !fresh, let t = tokenFromHostsFile() {
      token = t; return t
    }
    let t = (await run(Config.gh, ["auth", "token"])).out.trimmingCharacters(in: .whitespacesAndNewlines)
    token = t.isEmpty ? nil : t
    return t
  }

  /// Direct HTTP/2 REST helper returning decoded JSON + HTTP status code, with 401 token refresh retry.
  static func rest(_ path: String, method: String = "GET", body: [String: Any]? = nil, accept: String? = nil) async -> (data: Data?, status: Int) {
    let urlStr = path.hasPrefix("http") ? path : "\(apiBase)/\(path.hasPrefix("/") ? String(path.dropFirst()) : path)"
    guard let url = URL(string: urlStr) else { return (nil, 0) }
    for attempt in 0..<2 {
      var req = URLRequest(url: url)
      req.httpMethod = method
      req.setValue("bearer \(await auth(fresh: attempt == 1))", forHTTPHeaderField: "Authorization")
      if let accept { req.setValue(accept, forHTTPHeaderField: "Accept") }
      if let body {
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
      }
      guard let (d, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return (nil, 0) }
      if http.statusCode == 401 { continue }
      return (d, http.statusCode)
    }
    return (nil, 401)
  }

  static func graphql(_ query: String, _ vars: [String: Any] = [:]) async -> [String: Any]? {
    for attempt in 0..<2 {
      var req = URLRequest(url: URL(string: "\(apiBase)/graphql")!)
      req.httpMethod = "POST"
      req.setValue("bearer \(await auth(fresh: attempt == 1))", forHTTPHeaderField: "Authorization")
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      let payload: [String: Any] = vars.isEmpty ? ["query": query] : ["query": query, "variables": vars]
      req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
      guard let (d, resp) = try? await session.data(for: req) else { return nil }
      if (resp as? HTTPURLResponse)?.statusCode == 401 { continue }
      return (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["data"] as? [String: Any]
    }
    return nil
  }

  /// Raw GraphQL response including both `data` and `errors` (for access / SAML checks).
  static func graphqlRaw(_ query: String, _ vars: [String: Any] = [:]) async -> [String: Any]? {
    for attempt in 0..<2 {
      var req = URLRequest(url: URL(string: "\(apiBase)/graphql")!)
      req.httpMethod = "POST"
      req.setValue("bearer \(await auth(fresh: attempt == 1))", forHTTPHeaderField: "Authorization")
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      let payload: [String: Any] = vars.isEmpty ? ["query": query] : ["query": query, "variables": vars]
      req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
      guard let (d, resp) = try? await session.data(for: req) else { return nil }
      if (resp as? HTTPURLResponse)?.statusCode == 401 { continue }
      return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
    return nil
  }

  /// The whole change as one diff. GitHub refuses very large ones.
  static func diff(_ repo: String, _ n: Int) async -> (text: String?, note: String?) {
    var req = URLRequest(url: URL(string: "\(apiBase)/repos/\(repo)/pulls/\(n)")!)
    req.setValue("bearer \(await auth())", forHTTPHeaderField: "Authorization")
    req.setValue("application/vnd.github.v3.diff", forHTTPHeaderField: "Accept")
    guard let (d, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return (nil, "The diff could not be read") }
    if http.statusCode == 200 { return (String(decoding: d, as: UTF8.self), nil) }
    return (nil, http.statusCode == 406 ? "This change is too large for GitHub to send as one diff" : "The diff could not be read")
  }

  /// How many checks of the newest commit the page reads.
  static let checksRead = 100
  static let query = """
  query($o:String!,$r:String!,$n:Int!){viewer{login} repository(owner:$o,name:$r){pullRequest(number:$n){
  id number title url state isDraft createdAt body additions deletions changedFiles headRefName baseRefName headRefOid
  author{login}
  files(first:100){nodes{path viewerViewedState}}
  reviewRequests(first:20){nodes{requestedReviewer{... on User{login avatarUrl(size:64)}}}}
  latestReviews(first:20){nodes{author{login avatarUrl(size:64)} state}}
  comments(last:100){nodes{id author{login} body createdAt}}
  reviews(last:100){nodes{id author{login} state body submittedAt commit{oid}}}
  reviewThreads(first:100){nodes{id isResolved isOutdated path line startLine diffSide comments(first:40){nodes{id author{login} body createdAt diffHunk pullRequestReview{id}}}}}
  commits(last:100){totalCount nodes{commit{oid messageHeadline messageBody committedDate author{name user{login}} statusCheckRollup{state}}}}
  last:commits(last:1){nodes{commit{statusCheckRollup{contexts(first:\(checksRead)){nodes{__typename ... on CheckRun{name conclusion status detailsUrl startedAt completedAt} ... on StatusContext{context state targetUrl}}}}}}}
  }}}
  """

  static func detail(_ repo: String, _ n: Int, stamp: String) async -> PRDetail? {
    let parts = repo.split(separator: "/").map(String.init)
    guard parts.count == 2 else { return nil }
    async let page = graphql(query, ["o": parts[0], "r": parts[1], "n": n])
    async let change = diff(repo, n)
    let data = await page
    guard let pr = (data?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any] else { return nil }
    let me = ((data?["viewer"] as? [String: Any])?["login"] as? String ?? "").lowercased()
    func nodes(_ o: [String: Any], _ k: String) -> [[String: Any]] { (o[k] as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] }
    func login(_ o: [String: Any]) -> String { (o["author"] as? [String: Any])?["login"] as? String ?? "ghost" }
    func date(_ s: Any?) -> Date { (s as? String).flatMap(fastISO8601) ?? .distantPast }

    var events: [PRDetail.Event] = []
    for c in nodes(pr, "comments") {
      let at = c["createdAt"] as? String ?? ""
      events.append(.init(id: c["id"] as? String ?? at, review: false, author: login(c), state: "COMMENTED",
                          body: c["body"] as? String ?? "", at: date(at), key: at, threads: []))
    }
    var threads: [String: [PRDetail.Thread]] = [:]
    for t in nodes(pr, "reviewThreads") {
      let notes = nodes(t, "comments")
      guard let first = notes.first else { continue }
      let owner = (first["pullRequestReview"] as? [String: Any])?["id"] as? String ?? ""
      threads[owner, default: []].append(.init(
        id: t["id"] as? String ?? UUID().uuidString, path: t["path"] as? String ?? "", line: t["line"] as? Int,
        resolved: t["isResolved"] as? Bool ?? false, outdated: t["isOutdated"] as? Bool ?? false,
        hunk: first["diffHunk"] as? String ?? "",
        notes: notes.map { .init(id: $0["id"] as? String ?? UUID().uuidString, author: login($0), body: $0["body"] as? String ?? "", at: date($0["createdAt"])) },
        side: t["diffSide"] as? String, start: t["startLine"] as? Int))
    }
    var myLastOid: String?, myLastAt: Date?
    for r in nodes(pr, "reviews") where login(r).lowercased() == me {
      guard let at = r["submittedAt"] as? String, let oid = (r["commit"] as? [String: Any])?["oid"] as? String else { continue }
      if myLastAt == nil || date(at) > myLastAt! { myLastAt = date(at); myLastOid = oid }
    }
    var viewed: [String: String] = [:]
    for f in nodes(pr, "files") { if let p = f["path"] as? String { viewed[p] = f["viewerViewedState"] as? String ?? "UNVIEWED" } }
    // Who reviews it: what each said last, then the ones asked who have not said anything yet.
    var reviewers: [PRDetail.Reviewer] = []
    for r in nodes(pr, "latestReviews") {
      let a = r["author"] as? [String: Any]
      guard let l = a?["login"] as? String, l.lowercased() != login(pr).lowercased() else { continue }
      reviewers.append(.init(login: l, avatar: a?["avatarUrl"] as? String ?? "", state: r["state"] as? String ?? "COMMENTED"))
    }
    for r in nodes(pr, "reviewRequests") {
      guard let u = r["requestedReviewer"] as? [String: Any], let l = u["login"] as? String else { continue }
      if let i = reviewers.firstIndex(where: { $0.login == l }) { reviewers[i].state = "REQUESTED" }
      else { reviewers.append(.init(login: l, avatar: u["avatarUrl"] as? String ?? "", state: "REQUESTED")) }
    }
    for r in nodes(pr, "reviews") {
      guard let at = r["submittedAt"] as? String else { continue }  // not sent yet
      let id = r["id"] as? String ?? at
      let mine = threads[id] ?? []
      let body = r["body"] as? String ?? ""
      let state = r["state"] as? String ?? "COMMENTED"
      // A review with no words, no verdict and no place in the code only carries replies. Leave it out.
      if body.isEmpty, mine.isEmpty, state == "COMMENTED" { continue }
      events.append(.init(id: id, review: true, author: login(r), state: state, body: body, at: date(at), key: at, threads: mine))
    }
    events.sort { $0.at < $1.at }

    let commits = nodes(pr, "commits").compactMap { n -> PRDetail.Commit? in
      guard let c = n["commit"] as? [String: Any], let oid = c["oid"] as? String else { return nil }
      let a = c["author"] as? [String: Any]
      return .init(id: oid, message: c["messageHeadline"] as? String ?? "",
                   author: (a?["user"] as? [String: Any])?["login"] as? String ?? a?["name"] as? String ?? "",
                   at: date(c["committedDate"]), state: (c["statusCheckRollup"] as? [String: Any])?["state"] as? String ?? "")
    }
    // The newest commit that links its agent session wins.
    let logs = nodes(pr, "commits").reversed().lazy.compactMap { n -> String? in
      let body = (n["commit"] as? [String: Any])?["messageBody"] as? String ?? ""
      guard let r = body.range(of: #"(?m)^Agent-Logs-Url:\s*(https://\S+)"#, options: .regularExpression) else { return nil }
      let line = body[r]
      return line.range(of: "https://").map { String(line[$0.lowerBound...]) }
    }.first
    let rollup = ((nodes(pr, "last").first?["commit"] as? [String: Any])?["statusCheckRollup"] as? [String: Any]) ?? [:]
    var checks = nodes(rollup, "contexts").enumerated().map { i, c -> PRDetail.Check in
      if c["__typename"] as? String == "CheckRun" {
        let a = (c["startedAt"] as? String).flatMap(fastISO8601), b = (c["completedAt"] as? String).flatMap(fastISO8601)
        return .init(id: "\(i)", name: c["name"] as? String ?? "check", state: (c["conclusion"] as? String) ?? (c["status"] as? String) ?? "PENDING",
                     url: c["detailsUrl"] as? String ?? "", seconds: a.flatMap { a in b.map { Int($0.timeIntervalSince(a)) } })
      }
      return .init(id: "\(i)", name: c["context"] as? String ?? "status", state: c["state"] as? String ?? "PENDING", url: c["targetUrl"] as? String ?? "", seconds: nil)
    }
    checks.sort { ($0.rank, $0.name) < ($1.rank, $1.name) }
    let d = await change
    return PRDetail(
      number: n, nodeId: pr["id"] as? String ?? "", title: pr["title"] as? String ?? "", url: pr["url"] as? String ?? "",
      state: pr["state"] as? String ?? "OPEN", isDraft: pr["isDraft"] as? Bool ?? false, body: pr["body"] as? String ?? "",
      author: login(pr), createdAt: date(pr["createdAt"]), stamp: stamp,
      additions: pr["additions"] as? Int ?? 0, deletions: pr["deletions"] as? Int ?? 0, changedFiles: pr["changedFiles"] as? Int ?? 0,
      head: pr["headRefName"] as? String ?? "", base: pr["baseRefName"] as? String ?? "",
      commitCount: (pr["commits"] as? [String: Any])?["totalCount"] as? Int ?? commits.count,
      commits: commits, checks: checks, events: events, diff: d.text, diffNote: d.note, fetched: Date(),
      headOid: pr["headRefOid"] as? String, viewed: viewed, myLastOid: myLastOid, myLastAt: myLastAt, reviewers: reviewers, logs: logs)
  }

  /// A query or a change, with GitHub's own words when it says no.
  static func call(_ query: String, _ vars: [String: Any]) async -> (data: [String: Any]?, error: String?) {
    var req = URLRequest(url: URL(string: "\(apiBase)/graphql")!)
    req.httpMethod = "POST"
    req.setValue("bearer \(await auth())", forHTTPHeaderField: "Authorization")
    req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": vars])
    guard let (d, _) = try? await session.data(for: req), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return (nil, "GitHub could not be reached") }
    let err = (o["errors"] as? [[String: Any]])?.first?["message"] as? String
    return (o["data"] as? [String: Any], err)
  }

  /// What changed between two commits, as one diff: the "since your review" view.
  static func compare(_ repo: String, _ from: String, _ to: String) async -> (text: String?, note: String?) {
    var req = URLRequest(url: URL(string: "\(apiBase)/repos/\(repo)/compare/\(from)...\(to)")!)
    req.setValue("bearer \(await auth())", forHTTPHeaderField: "Authorization")
    req.setValue("application/vnd.github.v3.diff", forHTTPHeaderField: "Accept")
    guard let (d, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return (nil, "The changes could not be read") }
    if http.statusCode == 200 { return (String(decoding: d, as: UTF8.self), nil) }
    if http.statusCode == 404 { return (nil, "The commit you reviewed is gone: the branch was rewritten. Showing every change.") }
    return (nil, "The changes since your review could not be read")
  }

  /// Runs the failed jobs of a GitHub Actions run again.
  static func rerunFailed(_ repo: String, run: String) async -> Bool {
    var req = URLRequest(url: URL(string: "\(apiBase)/repos/\(repo)/actions/runs/\(run)/rerun-failed-jobs")!)
    req.httpMethod = "POST"
    req.setValue("bearer \(await auth())", forHTTPHeaderField: "Authorization")
    guard let (_, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return false }
    return http.statusCode == 201
  }
}

extension PRStore {
  private static let detailDir: URL = {
    let u = Config.supportDir.appendingPathComponent("details")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()
  private func detailFile(_ id: Int) -> URL { Self.detailDir.appendingPathComponent("\(Repos.repo(of: id).replacingOccurrences(of: "/", with: "_"))-\(Repos.number(of: id)).json") }

  /// Shows a pull request in the window. Whatever is in hand is shown at once; a fresh copy follows if the one shown is old.
  func open(_ id: Int, focus: String? = nil, tab: DetailTab = .talk) {
    if selfTestLog != nil { selfTestLog!.append("opened #\(Repos.number(of: id))") }
    nav.clash = nil
    opened = Opened(id: id, focus: focus, tab: tab)
    if !prs.contains(where: { $0.id == id }), asks.contains(where: { $0.id == id }) { nav.side = .review }
    seen(id)
    if demo { if details[id] == nil { loadDemoDetail(id) }; return }
    if let d = details[id], Date().timeIntervalSince(d.fetched) < 20 { return }
    warm(id, stamp: find(id)?.stamp ?? "", first: true, force: true)
  }

  /// Makes sure this pull request is ready to open: from disk if the saved copy is current, from GitHub if not.
  func warm(_ id: Int, stamp: String, first: Bool = false, force: Bool = false) {
    if demo || detailBusy.contains(id) { return }
    if !force, let d = details[id], d.stamp == stamp || stamp.isEmpty { return }
    detailBusy.insert(id)
    if first { detailWaiting.insert((id, stamp, force), at: 0) } else { detailWaiting.append((id, stamp, force)) }
    pump(urgent: first)
  }

  private func pump(urgent: Bool = false) {
    // Three at a time in the background. A pull request the user just opened never waits in line.
    while !detailWaiting.isEmpty, detailRunning < 3 || urgent {
      let (id, stamp, force) = detailWaiting.removeFirst()
      detailRunning += 1
      let file = detailFile(id), repo = Repos.repo(of: id), number = Repos.number(of: id), has = details[id] != nil
      Task.detached(priority: urgent ? .userInitiated : .utility) { [weak self] in
        // The saved copy first: it is on screen in a few milliseconds, even when GitHub is slow.
        var saved: PRDetail?
        if !has, let data = try? Data(contentsOf: file), let d = try? JSONDecoder().decode(PRDetail.self, from: data) {
          saved = d
          let p = Parsed.make(d)
          await self?.take(id, d, p)
        }
        if force || has || saved == nil || saved?.stamp != stamp {
          if let d = await GitHub.detail(repo, number, stamp: stamp) {
            let p = Parsed.make(d)
            if let data = try? JSONEncoder().encode(d) { try? data.write(to: file, options: .atomic) }
            await self?.take(id, d, p)
          }
        }
        await self?.done(id)
      }
      if urgent { break }
    }
  }

  func take(_ id: Int, _ d: PRDetail, _ p: Parsed) {
    parsed[id] = p
    details[id] = d
    // The description's pictures too, so they are there when the page opens.
    for b in p.body.prefix(60) { if case .image(let u, _) = b.kind { Pictures.shared.want(u, show: false) } }
  }

  private func done(_ id: Int) {
    detailRunning -= 1
    detailBusy.remove(id)
    pump()
  }

  /// After the list is read: get the top changed pull requests ready, and forget the ones that are gone.
  /// Any PR further down the list warms immediately on hover or click.
  func warmAll() {
    for p in prs.prefix(12) { warm(p.id, stamp: p.stamp) }
    // The ones that wait for you first, and not a whole busy repository at once.
    for p in asks.filter({ $0.ask?.yours == true }).prefix(12) { warm(p.id, stamp: p.stamp) }
    let keep = Set(prs.map(\.id)).union(asks.map(\.id)).union(team.map(\.id)).union(closed.map(\.id)).union(opened.map { [$0.id] } ?? [])
    for id in details.keys where !keep.contains(id) { details[id] = nil; parsed[id] = nil }
  }

  /// Posts a comment on the pull request, then reads it again.
  func comment(_ id: Int, _ text: String) async -> Bool {
    guard let node = details[id]?.nodeId, !node.isEmpty else { return false }
    let r = await GitHub.graphql("mutation($id:ID!,$body:String!){addComment(input:{subjectId:$id,body:$body}){clientMutationId}}", ["id": node, "body": text])
    guard r?["addComment"] != nil else { flash("The comment was not posted"); return false }
    warm(id, stamp: details[id]?.stamp ?? "", first: true, force: true)
    return true
  }
}

extension PR {
  /// Changes whenever something on the pull request does. A saved copy with the same stamp is still good.
  var stamp: String { updatedAt + headOid + failedChecks }
}

// The pulse: how Perch learns within a few seconds that something happened on a pull request, without
// reading everything over and over.
//
// GitHub pushes news only to servers, and Perch has none. So every few seconds Perch asks GitHub one small
// question: "has the list of my open pull requests changed since the copy I hold?" It sends the stamp of that
// copy along. While nothing changed GitHub answers "no" with an empty reply, which does not count against the
// account's hourly limit. The moment a review, a comment, a push or a merge lands, the answer is "yes", and only
// then does Perch do its full read. The once-a-minute read stays underneath for what this question cannot see,
// such as a check that finishes.
extension PRStore {
  func startPulse() {
    guard pulse == nil, !demo else { return }
    pulse = Task { [weak self] in
      var asked = "", others: [String: String] = [:]
      var askedOthers = Date.distantPast
      var wait = 4.0
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        guard let self, Settings.isSetUp else { wait = 5; continue }
        // Adaptive cadence: responsive while active, quiet when working in other apps or on Low Power Mode.
        let base: Double = ProcessInfo.processInfo.isLowPowerModeEnabled ? 20.0 : (NSApp.isActive ? 6.0 : 15.0)
        let repos = Repos.all
        if repos.joined() != asked { asked = repos.joined(); others = [:] }
        // One small question per repository: has the list of your open pull requests there changed?
        var changed = false, http: HTTPURLResponse?
        for repo in repos {
          guard let url = URL(string: "\(GitHub.apiBase)/repos/\(repo)/issues?creator=\(Config.author)&state=open&sort=updated&direction=desc&per_page=100") else { continue }
          var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
          req.setValue("bearer \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
          if let s = others["mine:" + repo] { req.setValue(s, forHTTPHeaderField: "If-None-Match") }
          guard let (_, resp) = try? await GitHub.session.data(for: req), let h = resp as? HTTPURLResponse else { http = nil; break }
          http = h
          if h.statusCode == 200 {
            let new = h.value(forHTTPHeaderField: "ETag") ?? ""
            if let was = others["mine:" + repo], was != new { changed = true }
            others["mine:" + repo] = new
          } else if h.statusCode != 304 { break }
        }
        guard let http else {
          wait = min(60, max(base, wait * 2))  // no network: ask less and less often until it is back
          continue
        }
        // The same question about everybody's open pull requests, for the ones that wait for your review.
        // Skip when the first check already returned an auth/rate-limit error.
        var othersChanged = false
        if http.statusCode == 200 || http.statusCode == 304 {
          for repo in repos {
            guard let u = URL(string: "\(GitHub.apiBase)/repos/\(repo)/pulls?state=open&sort=updated&direction=desc&per_page=100") else { continue }
            var q = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            q.setValue("bearer \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
            if let s = others["all:" + repo] { q.setValue(s, forHTTPHeaderField: "If-None-Match") }
            if let (_, r) = try? await GitHub.session.data(for: q), let h = r as? HTTPURLResponse, h.statusCode == 200 {
              let new = h.value(forHTTPHeaderField: "ETag") ?? ""
              if let was = others["all:" + repo], was != new {
                // Not taken while the last read is too fresh: the old stamp stays, so the next tick asks again.
                if Date().timeIntervalSince(askedOthers) > 15 { othersChanged = true; others["all:" + repo] = new }
              } else { others["all:" + repo] = new }
            }
          }
        }
        if othersChanged { askedOthers = Date(); await self.refreshAsks() }
        self.pulseAsked += 1
        switch http.statusCode {
        case 304, 200:
          wait = base
          if changed { self.pulseHits += 1; await self.refresh() } else { self.pulseQuiet += 1 }
        case 401:
          _ = await GitHub.auth(fresh: true)
          wait = 30
        case 403, 429:
          // GitHub asks for a pause. Take the one it names, or two minutes.
          wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 120
        default:
          wait = min(60, max(base, wait * 2))
        }
      }
    }
  }
}
