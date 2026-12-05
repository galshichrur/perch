// The other side of the app: pull requests that other people wrote and that wait for your review.
//
// They are shown in the same cards and rows as your own. Stacks stay together, the AI names the groups and
// writes one line under each title, and the dots on a row are your own reviews of it. What differs is the
// question a row answers: not "is mine approved yet" but "is it my turn".
import AppKit
import SwiftUI

/// Where a pull request stands for the person who reviews it.
enum Ask: String, Codable {
  case new       // asked, never reviewed
  case back      // reviewed, and the author changed it or asked again
  case waiting   // reviewed, the author has not moved
  case approved  // you said yes

  var label: String {
    switch self {
    case .new: return "New"
    case .back: return "Back to you"
    case .waiting: return "Waiting on author"
    case .approved: return "Approved by you"
    }
  }
  var color: Color {
    switch self {
    case .new: return Color(red: 0.27, green: 0.56, blue: 0.98)
    case .back: return Color(red: 0.97, green: 0.56, blue: 0.18)
    case .waiting: return Color.gray.opacity(0.7)
    case .approved: return Status.approved.color
    }
  }
  var icon: String {
    switch self {
    case .new: return "eye.fill"
    case .back: return "arrow.uturn.backward"
    case .waiting: return "hourglass"
    case .approved: return "checkmark"
    }
  }
  /// True when the next move is yours.
  var yours: Bool { self == .new || self == .back }
}

enum Side: String { case finish, mine, review, agents, tasks }

extension PR {
  /// The color of the dot at the start of the row.
  var dot: Color { ask?.color ?? status.color }
}

extension PRStore {
  private static let askListURL = Config.supportDir.appendingPathComponent("review.json")
  private struct SavedAsks: Codable { var repo: String; var prs: [PR] }

  /// A pull request by its number, yours or one you review.
  func find(_ id: Int) -> PR? { prs.first { $0.id == id } ?? asks.first { $0.id == id } }

  /// The list as it was when the app last ran, so this side is there with the first frame too.
  func restoreAsks() {
    if demo { return }
    guard let d = try? Data(contentsOf: Self.askListURL), let s = try? JSONDecoder().decode(SavedAsks.self, from: d), s.repo == Repos.all.joined(separator: ",") else { return }
    askList = s.prs
    asks = layout(askList, review: true)
    for p in askList { loadThumb(p); knownAsk[p.id] = Self.mark(p) }
  }

  private static func mark(_ p: PR) -> String { "\(p.ask?.rawValue ?? "")|\(p.rounds.last?.key ?? "")|\(p.ask == .back ? p.headOid : "")" }

  /// Reads every open pull request of the repository that asks for your review or that you already reviewed.
  func refreshAsks() async {
    if demo || askBusy || !Settings.isSetUp { return }
    askBusy = true
    defer { askBusy = false }
    let query = """
    query($a:String!,$b:String!){viewer{login}
    a:search(query:$a,type:ISSUE,first:60){nodes{...F}}
    b:search(query:$b,type:ISSUE,first:60){nodes{...F}}}
    fragment F on PullRequest{repository{nameWithOwner} number state title url updatedAt createdAt headRefName baseRefName headRefOid isDraft body additions deletions
    author{login avatarUrl(size:64)}
    last:commits(last:1){nodes{commit{authoredDate statusCheckRollup{state}}}}
    reviews(last:60){nodes{author{login} state submittedAt}}
    timelineItems(last:30,itemTypes:[REVIEW_REQUESTED_EVENT]){nodes{... on ReviewRequestedEvent{createdAt requestedReviewer{... on User{login}}}}}}
    """
    let base = "\(Repos.query) is:pr is:open -author:@me"
    // For trying this side on a repository where nobody asked you: PERCH_REVIEW_ALL=1 takes every open pull request of others.
    let wanted = ProcessInfo.processInfo.environment["PERCH_REVIEW_ALL"] == "1" ? "" : " review-requested:@me"
    guard let data = await GitHub.graphql(query, ["a": base + wanted, "b": base + " reviewed-by:@me"]) else { return }
    func nodes(_ o: [String: Any], _ k: String) -> [[String: Any]] { (o[k] as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] }
    func login(_ o: [String: Any], _ k: String = "author") -> String { (o[k] as? [String: Any])?["login"] as? String ?? "" }
    let me = ((data["viewer"] as? [String: Any])?["login"] as? String ?? viewer).lowercased()
    if !me.isEmpty, me != viewer.lowercased() { viewer = me }
    let iso = ISO8601DateFormatter()
    func key(_ o: [String: Any]) -> Int? {
      guard let num = o["number"] as? Int, let repo = Repos.named((o["repository"] as? [String: Any])?["nameWithOwner"] as? String) else { return nil }
      return Repos.id(repo, num)
    }
    let asked = Set(nodes(data, "a").compactMap(key))
    var seen: Set<Int> = []
    var list: [PR] = []
    for o in nodes(data, "a") + nodes(data, "b") {
      guard let n = key(o), seen.insert(n).inserted else { continue }
      if let state = o["state"] as? String, state != "OPEN" { continue }  // the search can list a merged one as open
      let commit = (nodes(o, "last").first?["commit"] as? [String: Any]) ?? [:]
      let checks = (commit["statusCheckRollup"] as? [String: Any])?["state"] as? String ?? ""
      var pr = PR(id: n, title: clean(o["title"] as? String ?? ""), url: o["url"] as? String ?? "",
                  head: o["headRefName"] as? String ?? "", base: o["baseRefName"] as? String ?? "",
                  updatedAt: o["updatedAt"] as? String ?? "", headOid: o["headRefOid"] as? String ?? "",
                  reviewDecision: "", failedChecks: ["FAILURE", "ERROR"].contains(checks) ? "Checks failed" : "", isDraft: o["isDraft"] as? Bool ?? false,
                  status: .unreviewed, note: "")
      let body = o["body"] as? String ?? ""
      pr.repo = Repos.repo(of: n)
      pr.author = login(o)
      pr.avatar = (o["author"] as? [String: Any])?["avatarUrl"] as? String ?? ""
      pr.plus = o["additions"] as? Int ?? 0
      pr.minus = o["deletions"] as? Int ?? 0
      let found = pictures(body)
      pr.images = found.map(\.1)
      pr.videos = films(body)
      pr.imageURL = (found.first { $0.0.lowercased().hasPrefix("after") } ?? found.first)?.1
      pr.lead = Self.lead(body)

      // Your own reviews are the dots. Several sent within a few minutes are one sitting: the firmest word counts.
      var rounds: [Round] = []
      for x in nodes(o, "reviews") where login(x).lowercased() == me {
        guard let t = x["submittedAt"] as? String, let at = iso.date(from: t) else { continue }
        let state = x["state"] as? String ?? ""
        if state == "PENDING" { continue }
        let status: Status = state == "APPROVED" ? .approved : (state == "CHANGES_REQUESTED" ? .blocked : .waiting)
        let note = state == "APPROVED" ? "You approved" : (state == "CHANGES_REQUESTED" ? "You asked for changes" : "You commented")
        if let l = rounds.last, at.timeIntervalSince(l.at) < 900 {
          let keep = status == .waiting && l.status != .waiting
          rounds[rounds.count - 1] = Round(at: at, key: t, status: keep ? l.status : status, note: keep ? l.note : note)
        } else {
          rounds.append(Round(at: at, key: t, status: status, note: note))
        }
      }
      pr.rounds = rounds
      let written = (commit["authoredDate"] as? String).flatMap { iso.date(from: $0) }
      let created = (o["createdAt"] as? String).flatMap { iso.date(from: $0) } ?? Date()
      let askedAt = nodes(o, "timelineItems").filter { login($0, "requestedReviewer").lowercased() == me }
        .compactMap { ($0["createdAt"] as? String).flatMap { iso.date(from: $0) } }.max()
      if let l = rounds.last {
        if l.status == .approved, !asked.contains(n) {
          pr.ask = .approved; pr.status = .approved
        } else if asked.contains(n) || (written ?? .distantPast) > l.at {
          pr.ask = .back
          pr.pendingSince = max(written ?? l.at, askedAt ?? l.at, l.at)
        } else {
          pr.ask = .waiting; pr.status = l.status
        }
      } else {
        pr.ask = .new
        pr.pendingSince = askedAt ?? created
      }
      list.append(pr)
    }
    askList = list
    askUpdated = Date()
    if let d = try? JSONEncoder().encode(SavedAsks(repo: Repos.all.joined(separator: ","), prs: list)) { try? d.write(to: Self.askListURL, options: .atomic) }
    let laid = layout(list, review: true)
    if laid != asks { asks = laid }
    for p in list { loadThumb(p) }
    // News: a pull request that became yours to look at since the last read.
    for p in list {
      let now = Self.mark(p), before = knownAsk[p.id]
      knownAsk[p.id] = now
      guard askLoaded, before != now, let a = p.ask, a.yours else { continue }
      fresh.insert(p.id)
      Herald.post(.init(id: p.id, status: .unreviewed, image: thumbs[p.id], tint: a.color, icon: a.icon))
    }
    knownAsk = knownAsk.filter { k, _ in list.contains { $0.id == k } }
    askLoaded = true
    nameGroups(list, review: true)
    loadStacks(list)
    warmAll()
  }

  /// Sends your review: the yes, back to the author, or a plain comment, with the comments on lines of code
  /// that waited for it. One call, so they all land together, the way GitHub sends a review.
  func review(_ id: Int, _ event: String, _ text: String, drafts: [Draft] = []) async -> Bool {
    let n = Repos.number(of: id)
    if demo {
      Feel.play(event == "APPROVE" ? .approved : .sent)
      flash(event == "APPROVE" ? "Approved #\(n)" : event == "REQUEST_CHANGES" ? "Sent #\(n) back to the author" : "Review sent on #\(n)")
      return true
    }
    guard let d = details[id], !d.nodeId.isEmpty else { flash("The pull request is still loading"); return false }
    var input: [String: Any] = ["pullRequestId": d.nodeId, "event": event]
    if !text.isEmpty { input["body"] = text }
    if let oid = d.headOid { input["commitOID"] = oid }
    if !drafts.isEmpty {
      input["threads"] = drafts.map { x -> [String: Any] in
        var t: [String: Any] = ["path": x.path, "line": x.line, "side": x.side, "body": x.body]
        if let s = x.start, s < x.line { t["startLine"] = s; t["startSide"] = x.side }
        return t
      }
    }
    let r = await GitHub.call("mutation($in:AddPullRequestReviewInput!){addPullRequestReview(input:$in){pullRequestReview{id}}}", ["in": input])
    guard r.data?["addPullRequestReview"] is [String: Any] else {
      Feel.play(.failed)
      // GitHub keeps one unsent review per person. One started on the website stands in the way of this one.
      if r.error?.lowercased().contains("pending") == true { flash("You have a review started on GitHub. Send or delete it there first.") }
      else { flash(r.error.map { "Not sent: \($0)" } ?? "The review was not sent") }
      return false
    }
    Feel.play(event == "APPROVE" ? .approved : .sent)
    flash(event == "APPROVE" ? "Approved #\(n)" : event == "REQUEST_CHANGES" ? "Sent #\(n) back to the author" : "Review sent on #\(n)")
    if event == "APPROVE" { Journal.note(.approved) }
    seen(id)
    warm(id, stamp: details[id]?.stamp ?? "", first: true, force: true)
    await refreshAsks()
    return true
  }

  func loadDemoAsks() {
    let now = Date()
    func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
    var list: [PR] = []
    func add(_ id: Int, _ title: String, _ line: String, by: String, _ ask: Ask, since: Double, size: (Int, Int), group: Int, kind: GroupKind, name: String,
             order: Int = 0, of count: Int = 0, stack: Int? = nil, rounds r: [(Double, Status)] = [], picture: Int? = nil) {
      var p = PR(id: id, title: title, url: "https://github.com/acme/atlas/pull/\(id)", head: "r\(id)", base: "main",
                 updatedAt: "", headOid: "", reviewDecision: "", failedChecks: "", isDraft: false, status: ask == .approved ? .approved : (r.last?.1 ?? .unreviewed), note: "")
      p.repo = "acme/atlas"; p.short = line; p.author = by; p.ask = ask; p.plus = size.0; p.minus = size.1
      p.group = group; p.kind = kind; p.groupName = name; p.order = order; p.stackNumber = stack
      p.hasParent = kind == .stack && order > 1; p.hasChild = kind == .stack && order < count
      p.rounds = r.enumerated().map { i, x in Round(at: ago(x.0), key: "a\(i)", status: x.1, note: "") }
      if ask.yours { p.pendingSince = ago(since) }
      list.append(p)
      if let picture { thumbs[id] = Self.demoPicture(picture) }
    }
    add(441, "Invoices as a table", "Replaces the card list so totals line up", by: "mira", .approved, since: 0, size: (212, 64), group: 1, kind: .stack, name: "Billing page", order: 1, of: 3, stack: 440, rounds: [(27, .blocked), (6, .approved)], picture: 2)
    add(442, "Download an invoice as PDF", "Adds a download button on every row", by: "mira", .back, since: 0.7, size: (148, 12), group: 1, kind: .stack, name: "Billing page", order: 2, of: 3, stack: 440, rounds: [(26, .blocked)], picture: 4)
    add(443, "Email the invoice to the account owner", "Sends the PDF when a payment clears", by: "mira", .new, since: 3, size: (96, 4), group: 1, kind: .stack, name: "Billing page", order: 3, of: 3, stack: 440)
    add(436, "Rate limit the public API", "Caps each key at sixty calls a minute", by: "jonas", .new, since: 5, size: (310, 41), group: 2, kind: .group, name: "API hardening")
    add(438, "Rotate API keys without downtime", "Keeps the old key alive for a day", by: "priya", .waiting, since: 0, size: (187, 90), group: 2, kind: .group, name: "API hardening", rounds: [(9, .blocked)])
    add(445, "Keyboard shortcuts for the board", "Moves cards with the arrow keys", by: "leo", .new, since: 0.4, size: (64, 8), group: 3, kind: .other, name: "On their own", picture: 1)
    add(433, "Faster first load of the dashboard", "Loads charts only when they scroll in", by: "priya", .approved, since: 0, size: (52, 130), group: 3, kind: .other, name: "On their own", rounds: [(20, .waiting), (2, .approved)])
    // `--many` adds a long list in one repository, to see how a busy day looks.
    if CommandLine.arguments.contains("--many") {
      let more: [(String, String, String, Ask)] = [
        ("Undo for card moves", "Keeps the last ten moves", "leo", .new), ("Drag files onto a card", "Uploads while you keep working", "mira", .new),
        ("Show who is viewing a board", "Small faces in the corner", "jonas", .back), ("Archive old boards", "Hides boards nobody opened in a year", "priya", .new),
        ("Faster image thumbnails", "Resizes once on upload", "leo", .waiting), ("Color labels for cards", "Six colors to pick from", "mira", .new),
        ("Sort cards by due date", "A new sort menu on each list", "jonas", .new), ("Fix a flicker on scroll", "Keeps the header still", "priya", .back),
        ("Mention people in comments", "Sends them a note", "leo", .new), ("Board templates", "Starts a board from a saved layout", "mira", .approved),
      ]
      for (i, m) in more.enumerated() {
        add(460 + i, m.0, m.1, by: m.2, m.3, since: Double(i) * 0.8 + 0.3, size: (40 + i * 23, 3 + i * 7), group: 3, kind: .other, name: "On their own",
            rounds: m.3 == .new ? [] : [(Double(i + 4), .blocked), (Double(i) * 0.5 + 0.2, m.3 == .approved ? .approved : .waiting)])
      }
    }
    colorGroups(&list, review: true)
    asks = list
    askUpdated = now
  }
}

/// A person's picture, small and round. Their initial stands in until the picture is there.
struct Face: View {
  let login: String
  let url: String
  var size: CGFloat = 14

  var body: some View {
    let hue = Double(abs(login.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 360 })) / 360
    ZStack {
      Circle().fill(Color(hue: hue, saturation: 0.45, brightness: 0.7))
      Text(login.prefix(1).uppercased()).font(.system(size: Zoom.s * size * 0.58, weight: .bold, design: .rounded)).foregroundStyle(.white)
      if let u = URL(string: url), !url.isEmpty {
        AsyncImage(url: u) { img in img.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear }
      }
    }
    .frame(width: z(size), height: z(size)).clipShape(Circle())
  }
}

/// The one bar above the list. Left: whose pull requests. Right: which repository.
struct SideSwitch: View {
  @ObservedObject var store: PRStore
  @ObservedObject var nav: Nav
  @ObservedObject private var board = Board.shared

  var body: some View {
    let waiting = store.asks.filter { $0.ask?.yours == true }.count
    HStack(spacing: z(2)) {
      // Work starts as a task, becomes a pull request, and ends in a review: the sides stand in that order.
      if T3.installed || demo { part(.tasks, "Tasks", board.waiting, Phase.needs.color) }
      part(.mine, "My PRs", store.prs.count, nil)
      part(.review, "To review", waiting, waiting > 0 ? Ask.new.color : nil)
      if T3.installed || demo { part(.agents, "Agents", 0, nil) }
      Spacer(minLength: z(8))
      if Repos.many, nav.side != .tasks { RepoMenu(store: store, nav: nav) }
    }
    .padding(.horizontal, z(12)).padding(.top, z(4)).padding(.bottom, z(8))
  }

  private func part(_ side: Side, _ title: String, _ count: Int, _ mark: Color?) -> some View {
    let on = nav.side == side
    return Button { if nav.side != side { Feel.play(.step) }; nav.side = side } label: {
      HStack(spacing: z(6)) {
        Text(title).font(.system(size: Zoom.s * 13, weight: .semibold)).foregroundStyle(on ? Color.primary : Color.secondary)
        if count > 0 {
          Text("\(count)").font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(mark ?? Color.secondary)
        }
      }
      .padding(.horizontal, z(12)).frame(height: z(28))
      .background { if on { Capsule().fill(Color.primary.opacity(0.12)) } }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help(side == .tasks ? "What you want done, each one planned and handed to an agent" : side == .mine ? "The pull requests you wrote" : side == .review ? "Pull requests of others that wait for your review" : "The agents each chat started, what they were told, and what came of it")
  }
}
