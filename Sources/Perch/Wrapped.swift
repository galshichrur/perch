// Perch Wrapped: your year of merging, as a short run of cards. The merged pull requests come from GitHub once
// and are kept on disk; what only Perch saw (merges from the app, reviews sent to a chat, Slack sends,
// conflicts solved) comes from a small log kept on this Mac. Nothing leaves the Mac.
import AppKit
import SwiftUI

// MARK: The log of what Perch saw

/// A few counts of what happened in Perch, with the day of each. Small, kept forever, only on this Mac.
@MainActor
enum Journal {
  enum Kind: String, Codable { case merged, relayed, slack, solved, sentBack, approved }
  struct Entry: Codable { let kind: Kind; let at: Date }

  private static let url = Config.supportDir.appendingPathComponent("journal.json")
  private static var cache: [Entry]?

  static var all: [Entry] {
    if let cache { return cache }
    let read = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    cache = read
    return read
  }

  static func note(_ kind: Kind, _ count: Int = 1) {
    guard !demo, count > 0 else { return }
    var list = all
    for _ in 0..<count { list.append(Entry(kind: kind, at: Date())) }
    cache = list
    if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
  }

  static func count(_ kind: Kind, in year: Int) -> Int {
    let cal = Calendar.current
    return all.filter { $0.kind == kind && cal.component(.year, from: $0.at) == year }.count
  }
}

// MARK: The year

struct YearPR: Codable, Equatable {
  let number: Int
  let repo: String
  let title: String
  let created: Date
  let merged: Date
  let plus: Int
  let minus: Int
  var lines: Int { plus + minus }
}

/// Everything the cards show, worked out once from the year's merges.
struct YearStats {
  var year: Int
  var soFar: Bool
  var count = 0, plus = 0, minus = 0
  var months = [Int](repeating: 0, count: 12)
  var weekdays = [Int](repeating: 0, count: 7)  // Sunday first
  var hours = [Int](repeating: 0, count: 24)
  var repos: [(String, Int)] = []
  var fastest: YearPR?
  var median: TimeInterval = 0
  var biggest: YearPR?
  var streak = 0
  var busiest: (Date, Int)?
  var reviewed = 0
  var reviewedMost: (String, Int)?
  var inPerch = 0, relayed = 0, slack = 0, solved = 0, sentBack = 0

  var topMonth: Int { months.indices.max { months[$0] < months[$1] } ?? 0 }
  var topDay: Int { weekdays.indices.max { weekdays[$0] < weekdays[$1] } ?? 0 }
  var topHour: Int { hours.indices.max { hours[$0] < hours[$1] } ?? 12 }
  var late: Double { count == 0 ? 0 : Double(hours[20...].reduce(0, +) + hours[..<5].reduce(0, +)) / Double(count) }
  var early: Double { count == 0 ? 0 : Double(hours[5..<9].reduce(0, +)) / Double(count) }
  var perchCount: Int { inPerch + relayed + slack + solved }

  @MainActor init(year: Int, soFar: Bool, prs: [YearPR], reviewed: Int, reviewedMost: (String, Int)?) {
    self.year = year; self.soFar = soFar; self.reviewed = reviewed; self.reviewedMost = reviewedMost
    let cal = Calendar.current
    count = prs.count
    plus = prs.reduce(0) { $0 + $1.plus }; minus = prs.reduce(0) { $0 + $1.minus }
    var perRepo: [String: Int] = [:], perDay: [Date: Int] = [:]
    for p in prs {
      months[cal.component(.month, from: p.merged) - 1] += 1
      weekdays[cal.component(.weekday, from: p.merged) - 1] += 1
      hours[cal.component(.hour, from: p.merged)] += 1
      perRepo[p.repo, default: 0] += 1
      perDay[cal.startOfDay(for: p.merged), default: 0] += 1
    }
    repos = perRepo.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { ($0.key, $0.value) }
    fastest = prs.filter { $0.merged > $0.created }.min { $0.merged.timeIntervalSince($0.created) < $1.merged.timeIntervalSince($1.created) }
    let waits = prs.map { $0.merged.timeIntervalSince($0.created) }.sorted()
    median = waits.isEmpty ? 0 : waits[waits.count / 2]
    biggest = prs.max { $0.lines < $1.lines }
    busiest = perDay.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }.map { ($0.key, $0.value) }
    // The longest run of days in a row with at least one merge.
    var run = 0, last: Date?
    for d in perDay.keys.sorted() {
      run = last.map { cal.dateComponents([.day], from: $0, to: d).day == 1 } == true ? run + 1 : 1
      streak = max(streak, run); last = d
    }
    if demo {
      inPerch = 41; relayed = 26; slack = 33; solved = 7; sentBack = 58
    } else {
      inPerch = Journal.count(.merged, in: year); relayed = Journal.count(.relayed, in: year); slack = Journal.count(.slack, in: year)
      solved = Journal.count(.solved, in: year); sentBack = Journal.count(.sentBack, in: year)
    }
  }

  /// Who you were this year, from the numbers. One name and the reason for it.
  var persona: (name: String, why: String, icon: String) {
    if late >= 0.3 { return ("The Night Owl", "\(Int(late * 100))% of your merges landed after 8 PM.", "moon.stars.fill") }
    if early >= 0.25 { return ("The Early Bird", "\(Int(early * 100))% of your merges landed before 9 AM.", "sunrise.fill") }
    if median > 0, median < 3 * 3600 { return ("The Sprinter", "Half your pull requests merged in under \(Wrapped.span(median)).", "hare.fill") }
    if streak >= 10 { return ("The Marathoner", "You merged \(streak) days in a row.", "figure.run") }
    if count > 0, (plus + minus) / count > 600 { return ("The Big Mover", "Your pull requests changed \((plus + minus) / count) lines on average.", "shippingbox.fill") }
    return ("The Steady Hand", "Week after week, you kept shipping.", "hand.raised.fill")
  }
}

@MainActor
final class Wrapped: ObservableObject {
  static let shared = Wrapped()
  enum State {
    case idle, loading(YearStats?), ready(YearStats), failed
    var stats: YearStats? {
      switch self { case .loading(let cached): return cached; case .ready(let value): return value; default: return nil }
    }
    var loading: Bool { if case .loading = self { return true }; return false }
    var failed: String? { if case .failed = self { return "Could not read your year from GitHub" }; return nil }
  }
  @Published private(set) var state = State.idle
  private var owner: String?
  private var read = LatestRead()
  var stats: YearStats? { state.stats }
  var loading: Bool { state.loading }
  var failed: String? { state.failed }
  func showDemo() { read.invalidate(); state = .ready(Self.demoStats()) }

  /// The year the cards are about. In the first half of January, still the year that just ended.
  static var year: Int {
    let now = Date(), cal = Calendar.current
    let y = cal.component(.year, from: now)
    return cal.component(.month, from: now) == 1 && cal.component(.day, from: now) <= 15 ? y - 1 : y
  }
  static var soFar: Bool { year == Calendar.current.component(.year, from: Date()) && Calendar.current.component(.month, from: Date()) < 12 }

  private struct Saved: Codable { var author: String; var at: Date; var prs: [YearPR]; var reviewed: Int; var who: String?; var whoCount: Int? }
  private var file: URL { Config.supportDir.appendingPathComponent("wrapped-\(Self.year).json") }

  /// Shows what is on disk at once, then reads GitHub again if that copy is more than a few hours old.
  func load() async {
    if demo { showDemo(); return }
    let y = Self.year, author = Config.author, key = "\(y):\(author)"
    if owner != key { read.invalidate(); owner = key; state = .idle }
    guard !loading else { return }
    if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d), s.author == author {
      state = .ready(YearStats(year: y, soFar: Self.soFar, prs: s.prs, reviewed: s.reviewed, reviewedMost: s.who.map { ($0, s.whoCount ?? 0) }))
      if Date().timeIntervalSince(s.at) < 6 * 3600 { return }
    }
    guard Settings.isSetUp, !author.isEmpty else { return }
    let ticket = read.begin()
    state = .loading(stats)
    func current() -> Bool {
      guard read.owns(ticket) else { return false }
      guard Config.author == author, Self.year == y else { state = .idle; return false }
      return true
    }
    let merged = await Self.readMerged(y, author: author)
    guard current() else { return }
    guard let prs = merged else {
      state = stats.map(State.ready) ?? .failed
      return
    }
    let (reviewed, who) = await Self.readReviewed(y, author: author)
    guard current() else { return }
    let saved = Saved(author: author, at: Date(), prs: prs, reviewed: reviewed, who: who?.0, whoCount: who?.1)
    if let d = try? JSONEncoder().encode(saved) { try? d.write(to: file, options: .atomic) }
    state = .ready(YearStats(year: y, soFar: Self.soFar, prs: prs, reviewed: reviewed, reviewedMost: who))
  }

  /// Every pull request you merged this year, a hundred at a time. GitHub's search stops at a thousand.
  private static func readMerged(_ y: Int, author: String) async -> [YearPR]? {
    let query = """
    query($q:String!,$after:String){search(query:$q,type:ISSUE,first:100,after:$after){pageInfo{hasNextPage endCursor}
    nodes{... on PullRequest{number title createdAt mergedAt additions deletions repository{nameWithOwner}}}}}
    """
    let iso = ISO8601DateFormatter()
    var out: [YearPR] = [], after: String?
    for _ in 0..<10 {
      var args = ["api", "graphql", "-f", "query=\(query)", "-f", "q=is:pr is:merged author:\(author) merged:\(y)-01-01..\(y)-12-31"]
      if let after { args += ["-f", "after=\(after)"] }
      let r = await run(Config.gh, args, timeout: 60)
      guard r.ok, let root = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
            let search = (root["data"] as? [String: Any])?["search"] as? [String: Any],
            let nodes = search["nodes"] as? [[String: Any]] else { return out.isEmpty ? nil : out }
      for o in nodes {
        guard let n = o["number"] as? Int, let m = (o["mergedAt"] as? String).flatMap(iso.date(from:)) else { continue }
        out.append(YearPR(number: n, repo: ((o["repository"] as? [String: Any])?["nameWithOwner"] as? String) ?? "", title: (o["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                          created: (o["createdAt"] as? String).flatMap(iso.date(from:)) ?? m, merged: m,
                          plus: o["additions"] as? Int ?? 0, minus: o["deletions"] as? Int ?? 0))
      }
      let info = search["pageInfo"] as? [String: Any]
      guard info?["hasNextPage"] as? Bool == true, let c = info?["endCursor"] as? String else { break }
      after = c
    }
    return out
  }

  /// How many pull requests of other people you reviewed this year, and whose you reviewed most.
  private static func readReviewed(_ y: Int, author: String) async -> (Int, (String, Int)?) {
    let query = """
    query($q:String!){search(query:$q,type:ISSUE,first:100){issueCount nodes{... on PullRequest{author{login}}}}}
    """
    let r = await run(Config.gh, ["api", "graphql", "-f", "query=\(query)", "-f", "q=is:pr reviewed-by:\(author) -author:\(author) updated:\(y)-01-01..\(y)-12-31"], timeout: 60)
    guard r.ok, let root = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
          let search = (root["data"] as? [String: Any])?["search"] as? [String: Any] else { return (0, nil) }
    var by: [String: Int] = [:]
    for o in search["nodes"] as? [[String: Any]] ?? [] {
      if let l = (o["author"] as? [String: Any])?["login"] as? String, !l.hasSuffix("[bot]") { by[l, default: 0] += 1 }
    }
    return (search["issueCount"] as? Int ?? 0, by.max { $0.value < $1.value }.map { ($0.key, $0.value) })
  }

  /// A made-up year, for pictures and for trying it with nothing connected.
  static func demoStats() -> YearStats {
    var seed: UInt64 = 42
    func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
    let cal = Calendar.current
    let titles = ["Offline mode for the editor", "Passkeys on sign in", "Export a board to PDF", "Search results load as you type", "Fix the footer links on phones",
                  "Rate limit the public API", "Dark theme for the settings page", "Undo for card moves", "Invite people by link", "Faster first load"]
    let repos = ["acme/atlas", "acme/atlas", "acme/atlas", "acme/atlas-api", "acme/site"]
    let weight = [6, 7, 9, 8, 11, 10, 7, 12, 14, 16, 31, 17]
    var prs: [YearPR] = []
    for (m, n) in weight.enumerated() {
      for i in 0..<n {
        var c = DateComponents(); c.year = year; c.month = m + 1; c.day = 1 + Int(next() * 27)
        let late = next() < 0.38
        c.hour = late ? 20 + Int(next() * 4) : 10 + Int(next() * 8); c.minute = Int(next() * 59)
        let merged = cal.date(from: c) ?? Date()
        let wait = i == 3 && m == 10 ? 720.0 : 1800 + next() * 3600 * 40
        let big = m == 8 && i == 2
        prs.append(YearPR(number: 300 + prs.count, repo: repos[Int(next() * Double(repos.count))], title: big ? "Move the editor to the new sync engine" : titles[Int(next() * Double(titles.count))],
                          created: merged.addingTimeInterval(-wait), merged: merged,
                          plus: big ? 3210 : 20 + Int(next() * 380), minus: big ? 1004 : Int(next() * 140)))
      }
    }
    // A run of days in a row in November.
    for d in 3...11 {
      var c = DateComponents(); c.year = year; c.month = 11; c.day = d; c.hour = 22
      prs.append(YearPR(number: 900 + d, repo: "acme/atlas", title: "Polish the sync toolbar", created: cal.date(from: c)!.addingTimeInterval(-7200), merged: cal.date(from: c)!, plus: 40, minus: 12))
    }
    return YearStats(year: year, soFar: false, prs: prs, reviewed: 212, reviewedMost: ("jonas", 48))
  }

  /// "12 minutes", "3 hours", "2 days".
  nonisolated static func span(_ t: TimeInterval) -> String {
    let m = Int(t / 60)
    if m < 60 { return m == 1 ? "1 minute" : "\(max(m, 1)) minutes" }
    let h = m / 60
    if h < 48 { return h == 1 ? "1 hour" : "\(h) hours" }
    return "\(h / 24) days"
  }

  // MARK: Window

  private static var window: NSWindow?
  private static var keys: Any?

  static func open() {
    let size = NSSize(width: 420, height: 720)
    if window == nil {
      let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isMovableByWindowBackground = true
      w.isReleasedWhenClosed = false
      w.appearance = NSAppearance(named: .darkAqua)
      w.backgroundColor = NSColor(Paint.ink)
      w.standardWindowButton(.miniaturizeButton)?.isHidden = true
      w.standardWindowButton(.zoomButton)?.isHidden = true
      w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      window = w
      keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
        guard let w = window, e.window === w else { return e }
        switch e.keyCode {
        case 53: w.orderOut(nil)
        case 123: Story.shared.step(-1)
        case 124, 49: Story.shared.step(1)
        default: return e
        }
        return nil
      }
    }
    Story.shared.restart()
    // The window keeps its own size. Left to itself, the page would stretch it to the height of the tallest card.
    let host = NSHostingView(rootView: WrappedView(wrapped: shared, story: Story.shared).frame(width: size.width, height: size.height))
    host.sizingOptions = []
    window?.contentView = host
    window?.contentMinSize = size
    window?.contentMaxSize = size
    if let screen = NSScreen.main?.visibleFrame {
      window?.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height), display: false)
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    Task { await shared.load() }
  }
}

// MARK: The cards

/// Flat colors, one to a card. No gradients.
enum Paint {
  static let ink = Color(red: 0.07, green: 0.07, blue: 0.08)
  static let purple = Color(red: 0.49, green: 0.33, blue: 0.95)
  static let mint = Color(red: 0.24, green: 0.85, blue: 0.59)
  static let coral = Color(red: 1.0, green: 0.42, blue: 0.34)
  static let sky = Color(red: 0.30, green: 0.58, blue: 1.0)
  static let sun = Color(red: 1.0, green: 0.82, blue: 0.25)
  static let pink = Color(red: 1.0, green: 0.48, blue: 0.78)
  static let teal = Color(red: 0.10, green: 0.72, blue: 0.68)
  static let cream = Color(red: 0.97, green: 0.95, blue: 0.90)
}

enum Slide: CaseIterable {
  case intro, merged, months, rhythm, streak, fastest, biggest, repos, reviews, perch, persona, summary

  var paint: (bg: Color, fg: Color) {
    switch self {
    case .intro: return (Paint.ink, Paint.cream)
    case .merged: return (Paint.mint, Paint.ink)
    case .months: return (Paint.sky, Paint.ink)
    case .rhythm: return (Paint.coral, Paint.ink)
    case .streak: return (Paint.pink, Paint.ink)
    case .fastest: return (Paint.sun, Paint.ink)
    case .biggest: return (Paint.purple, Paint.cream)
    case .repos: return (Paint.teal, Paint.ink)
    case .reviews: return (Paint.cream, Paint.ink)
    case .perch: return (Paint.ink, Paint.cream)
    case .persona: return (Paint.sun, Paint.ink)
    case .summary: return (Paint.ink, Paint.cream)
    }
  }
}

/// Which card is up, and the clock that turns to the next one.
@MainActor
final class Story: ObservableObject {
  static let shared = Story()
  @Published var index = 0
  @Published var started = Date()
  @Published var still = false  // a picture: no clock, everything already in place
  var cards: [Slide] = Slide.allCases
  static let seconds = 6.5
  private var timer: Timer?

  func restart() { index = 0; tick() }
  func step(_ d: Int) {
    let i = index + d
    guard i >= 0, i < cards.count else { if i >= cards.count { index = cards.count - 1 }; return }
    withAnimation(.easeOut(duration: 0.2)) { index = i }
    tick()
  }
  private func tick() {
    started = Date()
    timer?.invalidate()
    guard !still, index < cards.count - 1 else { return }
    let t = Timer(timeInterval: Self.seconds, repeats: false) { [weak self] _ in Task { @MainActor in self?.step(1) } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
  func pause() { timer?.invalidate() }
  func resume() {
    guard !still, index < cards.count - 1 else { return }
    let left = max(0.8, Self.seconds - Date().timeIntervalSince(started))
    let t = Timer(timeInterval: left, repeats: false) { [weak self] _ in Task { @MainActor in self?.step(1) } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
}

struct WrappedView: View {
  @ObservedObject var wrapped: Wrapped
  @ObservedObject var story: Story

  var body: some View {
    let cards = wrapped.stats.map(cardsFor) ?? [.intro]
    let card = cards[min(story.index, cards.count - 1)]
    ZStack {
      card.paint.bg.ignoresSafeArea()
      if let s = wrapped.stats {
        CardView(card: card, s: s, fg: card.paint.fg, still: story.still)
          .id(card)
          .transition(.opacity)
      } else {
        VStack(spacing: 14) {
          Text(String(Wrapped.year)).font(.system(size: 96, weight: .black, design: .rounded)).foregroundStyle(Paint.cream)
          Text(wrapped.failed ?? "Reading your year").font(.system(size: 15, weight: .medium)).foregroundStyle(Paint.cream.opacity(0.6))
          if wrapped.failed == nil { ProgressView().controlSize(.small).tint(Paint.cream) }
        }
      }
      // Tap the right side for the next card, the left side to go back.
      HStack(spacing: 0) {
        Color.clear.contentShape(Rectangle()).frame(maxWidth: 120).onTapGesture { story.step(-1) }
        Color.clear.contentShape(Rectangle()).onTapGesture { story.step(1) }
      }
      .allowsHitTesting(card != .summary)
      VStack {
        Bars(count: cards.count, index: min(story.index, cards.count - 1), started: story.started, still: story.still, fg: card.paint.fg)
          .padding(.top, 34).padding(.horizontal, 18)
        Spacer()
      }
    }
    .animation(.easeOut(duration: 0.25), value: card)
    .onChange(of: cards.count) { _, n in story.cards = cards; if story.index >= n { story.index = n - 1 } }
    .onAppear { story.cards = cards }
    .preferredColorScheme(.dark)
  }

  private func cardsFor(_ s: YearStats) -> [Slide] {
    Slide.allCases.filter { c in
      switch c {
      case .reviews: return s.reviewed > 0
      case .perch: return s.perchCount > 0
      case .fastest: return s.fastest != nil
      case .biggest: return s.biggest != nil
      case .streak: return s.streak >= 2
      case .merged, .months, .rhythm, .repos, .persona: return s.count > 0
      default: return true
      }
    }
  }
}

/// The thin bars at the top, one a card. The one up fills as its time runs.
private struct Bars: View {
  let count: Int
  let index: Int
  let started: Date
  let still: Bool
  let fg: Color

  var body: some View {
    TimelineView(.animation(paused: still)) { t in
      HStack(spacing: 4) {
        ForEach(0..<count, id: \.self) { i in
          GeometryReader { g in
            let part = i < index ? 1 : (i > index ? 0 : (still ? 1 : min(1, t.date.timeIntervalSince(started) / Story.seconds)))
            Capsule().fill(fg.opacity(0.22))
              .overlay(alignment: .leading) { Capsule().fill(fg.opacity(0.85)).frame(width: g.size.width * part) }
          }
          .frame(height: 3)
        }
      }
    }
  }
}

/// A number that counts up to its value when the card comes in.
private struct CountUp: View, Animatable {
  var value: Double
  var prefix = ""
  var animatableData: Double { get { value } set { value = newValue } }
  var body: some View { Text(prefix + Int(value).formatted()) }
}

private struct CardView: View {
  let card: Slide
  let s: YearStats
  let fg: Color
  let still: Bool
  @StateObject private var shownBox = Box(false)
  private var shown: Bool { shownBox.v }

  private let months = Calendar.current.monthSymbols
  private let days = Calendar.current.weekdaySymbols

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Spacer(minLength: 70)
      content
      Spacer(minLength: 40)
      footer
    }
    .padding(.horizontal, 32).padding(.bottom, 28)
    .foregroundStyle(fg)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .onAppear {
      if still { shownBox.v = true; return }
      withAnimation(.spring(response: 0.6, dampingFraction: 0.82).delay(0.05)) { shownBox.v = true }
    }
  }

  // Each line comes up a little after the one above it.
  private func rise<V: View>(_ v: V, _ step: Int) -> some View {
    v.opacity(shown ? 1 : 0).offset(y: shown ? 0 : 22)
      .animation(still ? nil : .spring(response: 0.55, dampingFraction: 0.8).delay(0.08 + Double(step) * 0.11), value: shown)
  }

  private func small(_ s: String) -> some View { Text(s).font(.system(size: 17, weight: .semibold)).opacity(0.75) }
  private func huge(_ v: Double, prefix: String = "", size: CGFloat = 112) -> some View {
    CountUp(value: shown ? v : 0, prefix: prefix).font(.system(size: size, weight: .black, design: .rounded)).monospacedDigit()
      .minimumScaleFactor(0.4).lineLimit(1)
      .animation(still ? nil : .easeOut(duration: 1.3).delay(0.2), value: shown)
  }
  private func line(_ s: String) -> some View { Text(s).font(.system(size: 26, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true) }

  private var title: String { s.soFar ? "\(s.year) so far" : "\(s.year)" }

  @ViewBuilder private var content: some View {
    switch card {
    case .intro:
      rise(small("Perch Wrapped"), 0)
      rise(Text(title).font(.system(size: s.soFar ? 72 : 120, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1), 1)
      rise(line("Your year of merging.").opacity(0.8), 2).padding(.top, 8)
    case .merged:
      rise(small("This year you merged"), 0)
      huge(Double(s.count))
      rise(line("pull requests."), 2)
      rise(HStack(spacing: 18) {
        Text("+" + s.plus.formatted()); Text("−" + s.minus.formatted()).opacity(0.6)
      }.font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit()), 3).padding(.top, 26)
      rise(small("lines added and removed"), 4).padding(.top, 2)
    case .months:
      rise(small("Your biggest month"), 0)
      rise(Text(months[s.topMonth]).font(.system(size: 68, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1), 1)
      rise(line("\(s.months[s.topMonth]) merges."), 2)
      MonthBars(months: s.months, top: s.topMonth, fg: fg, shown: shown, still: still).frame(height: 150).padding(.top, 34)
    case .rhythm:
      rise(small("Your favorite day to merge"), 0)
      rise(Text(days[s.topDay]).font(.system(size: 72, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1), 1)
      rise(line("Most of them around \(hour(s.topHour))."), 2)
      rise(DayDots(days: s.weekdays, top: s.topDay, fg: fg), 3).padding(.top, 34)
    case .streak:
      rise(small("Your longest run"), 0)
      huge(Double(s.streak))
      rise(line("days in a row with a merge."), 2)
      if let b = s.busiest {
        rise(small("Busiest day: \(b.0.formatted(.dateTime.month(.wide).day())), with \(b.1) merges."), 3).padding(.top, 26)
      }
    case .fastest:
      if let f = s.fastest {
        rise(small("Your fastest merge"), 0)
        rise(Text(Wrapped.span(f.merged.timeIntervalSince(f.created))).font(.system(size: 64, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1), 1)
        rise(line("from open to merged."), 2)
        rise(Text(f.title).font(.system(size: 17, weight: .semibold)).lineLimit(2).opacity(0.75), 3).padding(.top, 26)
        rise(small("Half your pull requests merged within \(Wrapped.span(s.median))."), 4).padding(.top, 14)
      }
    case .biggest:
      if let b = s.biggest {
        rise(small("Your biggest one"), 0)
        huge(Double(b.lines), size: 96)
        rise(line("lines changed."), 2)
        rise(Text(b.title).font(.system(size: 17, weight: .semibold)).lineLimit(2).opacity(0.75), 3).padding(.top, 26)
        rise(small("+\(b.plus.formatted())  −\(b.minus.formatted())  in \(Repos.short(b.repo))"), 4).padding(.top, 6)
      }
    case .repos:
      rise(small("Where you shipped"), 0)
      rise(Text(Repos.short(s.repos.first?.0 ?? "")).font(.system(size: 64, weight: .black, design: .rounded)).minimumScaleFactor(0.4).lineLimit(1), 1)
      rise(line("\(s.repos.first?.1 ?? 0) of your merges."), 2)
      VStack(alignment: .leading, spacing: 12) {
        ForEach(Array(s.repos.prefix(5).enumerated()), id: \.offset) { i, r in
          rise(HStack {
            Text("\(i + 1)").font(.system(size: 15, weight: .black, design: .rounded)).opacity(0.5).frame(width: 18, alignment: .leading)
            Text(Repos.short(r.0)).font(.system(size: 17, weight: .bold))
            Spacer()
            Text("\(r.1)").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit().opacity(0.7)
          }, 3 + i)
        }
      }
      .padding(.top, 30)
    case .reviews:
      rise(small("You reviewed"), 0)
      huge(Double(s.reviewed))
      rise(line("pull requests by other people."), 2)
      if let w = s.reviewedMost, w.1 > 1 {
        rise(small("Most of them by \(w.0)."), 3).padding(.top, 26)
      }
    case .perch:
      rise(small("With Perch"), 0)
      rise(line("A few things you did without leaving the menu bar."), 1).padding(.bottom, 26)
      VStack(alignment: .leading, spacing: 18) {
        let rows: [(Int, String)] = [(s.inPerch, "merged in Perch"), (s.relayed, "reviews sent to a chat"), (s.slack, "sent to Slack for review"), (s.solved, "conflicts solved"), (s.sentBack, "reviews that asked for changes")]
        ForEach(Array(rows.filter { $0.0 > 0 }.enumerated()), id: \.offset) { i, r in
          rise(HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(r.0.formatted()).font(.system(size: 40, weight: .black, design: .rounded)).monospacedDigit().frame(minWidth: 90, alignment: .leading)
            Text(r.1).font(.system(size: 17, weight: .semibold)).opacity(0.75)
          }, 2 + i)
        }
      }
    case .persona:
      let p = s.persona
      rise(small("This year you were"), 0)
      rise(Image(systemName: p.icon).font(.system(size: 64, weight: .bold)).padding(.vertical, 18), 1)
      rise(Text(p.name).font(.system(size: 56, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(2), 2)
      rise(line(p.why).opacity(0.8), 3).padding(.top, 10)
    case .summary:
      Summary(s: s).scaleEffect(shown ? 1 : 0.94).opacity(shown ? 1 : 0)
        .animation(still ? nil : .spring(response: 0.5, dampingFraction: 0.8), value: shown)
    }
  }

  @ViewBuilder private var footer: some View {
    if card == .summary {
      HStack(spacing: 10) {
        WrapButton(title: "Save picture", icon: "arrow.down.to.line") { Summary.save(s) }
        WrapButton(title: "Copy", icon: "doc.on.doc") { Summary.copy(s) }
      }
    } else {
      Text("perch").font(.system(size: 14, weight: .heavy, design: .rounded)).opacity(0.45)
    }
  }

  private func hour(_ h: Int) -> String {
    var c = DateComponents(); c.hour = h
    return (Calendar.current.date(from: c) ?? Date()).formatted(.dateTime.hour().minute())
  }
}

private struct MonthBars: View {
  let months: [Int]
  let top: Int
  let fg: Color
  let shown: Bool
  let still: Bool

  var body: some View {
    let most = max(months.max() ?? 1, 1)
    let letters = Calendar.current.veryShortMonthSymbols
    HStack(alignment: .bottom, spacing: 7) {
      ForEach(0..<12, id: \.self) { i in
        VStack(spacing: 6) {
          RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fg.opacity(i == top ? 1 : 0.28))
            .frame(height: max(4, 120 * CGFloat(months[i]) / CGFloat(most)) * (shown ? 1 : 0.02), alignment: .bottom)
            .frame(maxHeight: 120, alignment: .bottom)
            .animation(still ? nil : .spring(response: 0.7, dampingFraction: 0.75).delay(0.3 + Double(i) * 0.04), value: shown)
          Text(letters[i]).font(.system(size: 11, weight: .bold)).opacity(i == top ? 1 : 0.5)
        }
      }
    }
  }
}

private struct DayDots: View {
  let days: [Int]
  let top: Int
  let fg: Color

  var body: some View {
    let most = max(days.max() ?? 1, 1)
    let letters = Calendar.current.veryShortWeekdaySymbols
    HStack(spacing: 14) {
      ForEach(0..<7, id: \.self) { i in
        VStack(spacing: 8) {
          Circle().fill(fg.opacity(i == top ? 1 : 0.28)).frame(width: 10 + 26 * CGFloat(days[i]) / CGFloat(most), height: 10 + 26 * CGFloat(days[i]) / CGFloat(most))
            .frame(width: 36, height: 36)
          Text(letters[i]).font(.system(size: 11, weight: .bold)).opacity(i == top ? 1 : 0.5)
        }
      }
    }
  }
}

/// The last card: the year on one page, made to be saved and shared.
private struct Summary: View {
  let s: YearStats

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(alignment: .firstTextBaseline) {
        Text(s.soFar ? "\(s.year) so far" : String(s.year)).font(.system(size: 40, weight: .black, design: .rounded))
        Spacer()
        Text("Perch Wrapped").font(.system(size: 13, weight: .bold)).opacity(0.6)
      }
      Text(s.persona.name).font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(Paint.sun)
      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 18) {
        GridRow { tile(s.count.formatted(), "merged", Paint.mint); tile((s.plus + s.minus).formatted(), "lines changed", Paint.sky) }
        GridRow { tile(Calendar.current.shortMonthSymbols[s.topMonth], "best month", Paint.coral); tile("\(s.streak)", "days in a row", Paint.pink) }
        GridRow { tile(Repos.short(s.repos.first?.0 ?? "-"), "top repository", Paint.teal)
          if s.reviewed > 0 { tile(s.reviewed.formatted(), "reviewed", Paint.purple) } else { tile(Calendar.current.shortWeekdaySymbols[s.topDay], "favorite day", Paint.purple) } }
      }
      Text("perchgit.com").font(.system(size: 13, weight: .heavy, design: .rounded)).opacity(0.45)
    }
    .padding(24)
    .foregroundStyle(Paint.cream)
    .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.06)))
  }

  private func tile(_ big: String, _ small: String, _ c: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(big).font(.system(size: 28, weight: .black, design: .rounded)).monospacedDigit().foregroundStyle(c).lineLimit(1).minimumScaleFactor(0.5)
      Text(small).font(.system(size: 12, weight: .semibold)).opacity(0.6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @MainActor static func image(_ s: YearStats) -> NSImage? {
    let r = ImageRenderer(content: Summary(s: s).frame(width: 380).padding(20).background(Paint.ink).environment(\.colorScheme, .dark))
    r.scale = 2
    return r.nsImage
  }
  @MainActor static func save(_ s: YearStats) {
    guard let img = image(s), let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    let dir = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    let url = dir.appendingPathComponent("Perch Wrapped \(s.year).png")
    try? png.write(to: url)
    NSWorkspace.shared.activateFileViewerSelecting([url])
    Feel.play(.copied)
  }
  @MainActor static func copy(_ s: YearStats) {
    guard let img = image(s) else { return }
    NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([img])
    Feel.play(.copied)
  }
}

private struct WrapButton: View {
  let title: String
  let icon: String
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: icon).font(.system(size: 14, weight: .bold))
        .padding(.horizontal, 18).frame(height: 40)
        .foregroundStyle(Paint.ink)
        .background(Capsule().fill(Paint.cream.opacity(h.v ? 1 : 0.9)))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).onHover { Hover.set(h, $0) }
  }
}

// MARK: In the app

/// Wrapped in the app's empty middle: a small fanned deck of the cards, that spreads under the pointer.
/// A click plays the whole run.
struct WrappedTeaser: View {
  var room: CGFloat = 1000  // the width of the column it sits in
  @ObservedObject var wrapped = Wrapped.shared
  @StateObject private var h = Box(false)
  @StateObject private var shown = Box(false)

  var body: some View {
    let s = wrapped.stats
    let faces: [(Color, Color, String, String)] = s.map { s in [
      (Paint.mint, Paint.ink, s.count.formatted(), "merged"),
      (Paint.sky, Paint.ink, Calendar.current.shortMonthSymbols[s.topMonth], "best month"),
      (Paint.coral, Paint.ink, s.streak > 1 ? "\(s.streak)" : Calendar.current.shortWeekdaySymbols[s.topDay], s.streak > 1 ? "days in a row" : "best day"),
      (Paint.sun, Paint.ink, "", s.persona.name),
    ] } ?? [(Paint.mint, Paint.ink, "2", ""), (Paint.sky, Paint.ink, "0", ""), (Paint.coral, Paint.ink, "2", ""), (Paint.sun, Paint.ink, "6", "")]
    let icon = s?.persona.icon ?? "sparkle"
    VStack(spacing: z(26)) {
      ZStack {
        ForEach(0..<4, id: \.self) { i in
          let k = Double(i) - 1.5
          mini(faces[i], icon: i == 3 && s != nil ? icon : nil)
            .rotationEffect(.degrees(shown.v ? k * (h.v ? 8 : 5) : 0), anchor: .bottom)
            .offset(x: shown.v ? CGFloat(k) * z(h.v ? 112 : 100) : 0, y: shown.v ? (h.v ? -z(10) : 0) + abs(CGFloat(k)) * z(h.v ? 9 : 6) : z(20))
            .animation(.spring(response: 0.42, dampingFraction: 0.7).delay(shown.v && !h.v ? Double(i) * 0.05 : 0), value: shown.v)
            .animation(.spring(response: 0.34, dampingFraction: 0.66), value: h.v)
        }
      }
      .frame(width: z(470), height: z(190))
      // A narrow middle column gets a smaller deck, never one that runs past its edges.
      .scaleEffect(min(1, room / z(500)))
      .frame(height: z(190) * min(1, room / z(500)))
      .contentShape(Rectangle())
      .onHover { Hover.set(h, $0) }
      .onTapGesture { Wrapped.open() }

      VStack(spacing: z(6)) {
        Text(s.map { $0.soFar ? "Your \(String($0.year)) so far" : "Your \(String($0.year)) Wrapped" } ?? "Your \(String(Wrapped.year)) Wrapped")
          .font(.system(size: Zoom.s * 22, weight: .heavy, design: .rounded))
        Text(s.map { "\($0.count) merges. \(Calendar.current.monthSymbols[$0.topMonth]) was your month." } ?? (wrapped.loading ? "Reading your year" : "Your year of merging, in a few cards"))
          .font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
      }
      Button { Wrapped.open() } label: {
        Label("Play", systemImage: "play.fill").font(.system(size: Zoom.s * 13, weight: .bold))
          .padding(.horizontal, z(18)).frame(height: z(34))
          .foregroundStyle(Color(nsColor: .windowBackgroundColor))
          .background(Capsule().fill(Color.primary))
          .contentShape(Capsule())
      }
      .buttonStyle(.plain).help("Play Perch Wrapped")
    }
    .onAppear {
      shown.v = Story.shared.still
      if !Story.shared.still { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { shown.v = true } }
      Task { await wrapped.load() }
    }
  }

  private func mini(_ f: (Color, Color, String, String), icon: String?) -> some View {
    VStack(alignment: .leading, spacing: z(2)) {
      Spacer(minLength: 0)
      if let icon { Image(systemName: icon).font(.system(size: Zoom.s * 24, weight: .bold)).padding(.bottom, z(6)) }
      if !f.2.isEmpty {
        Text(f.2).font(.system(size: Zoom.s * (f.3.isEmpty ? 54 : 30), weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
      }
      if !f.3.isEmpty { Text(f.3).font(.system(size: Zoom.s * 11, weight: .bold)).lineLimit(2).opacity(0.7) }
    }
    .foregroundStyle(f.1)
    .padding(z(12))
    .frame(width: z(104), height: z(150), alignment: .leading)
    .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(f.0))
    .shadow(color: .black.opacity(0.18), radius: z(8), y: z(3))
  }
}
