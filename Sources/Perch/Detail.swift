// One pull request, inside the window: what GitHub's page shows, in the app's own glass and colors.
import AppKit
import SwiftUI

struct DiffLine: Identifiable {
  let id: Int
  let kind: UInt8  // 0 unchanged, 1 added, 2 removed, 3 the "@@" line, 4 the fold between two changes
  let old: Int
  let new: Int
  let text: String
  var rich: AttributedString? = nil  // the text in the colors of its language
  var fold: Gap? = nil               // kind 4: which gap it is and how much of it is hidden
}

/// The unchanged lines between two changes that are not shown, and the row that shows more of them.
struct Gap: Equatable {
  let gap: Int      // 0 is above the first change; the last one is below the last change
  let hidden: Int   // lines still hidden, or -1 when the file has not been read yet
  let top: Bool     // more can be shown at its top, under the change above it
  let bottom: Bool  // more can be shown at its bottom, over the change below it
}

/// One row of the side by side view: the old line at the left, the new one at the right.
struct Pair: Identifiable {
  let id: Int
  let left: DiffLine?
  let right: DiffLine?
}

struct DiffFile: Identifiable {
  let id: Int
  var path: String
  var adds = 0
  var dels = 0
  var note = ""
  var lines: [DiffLine] = []
  var pairs: [Pair] = []
  /// Long or machine-written files start folded, so the page opens on what a person wrote.
  var folded: Bool {
    lines.count > 400 || path.hasSuffix(".lock") || path.hasSuffix("lock.yaml") || path.hasSuffix("lock.json") || path.hasSuffix(".snap") || path.hasSuffix(".svg") || path.hasSuffix(".min.js")
  }

  static func parse(_ diff: String) -> [DiffFile] {
    var files: [DiffFile] = []
    var n = 0, old = 0, new = 0
    var inHunk = false
    var lang: Syntax.Lang?
    diff.enumerateLines { line, _ in
      if line.hasPrefix("diff --git ") {
        let path = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? line
        files.append(DiffFile(id: files.count, path: path))
        lang = Syntax.lang(path)
        inHunk = false
        return
      }
      guard !files.isEmpty else { return }
      let i = files.count - 1
      if line.hasPrefix("@@") {
        inHunk = true
        let parts = line.split(separator: " ")
        if parts.count > 2 {
          old = Int(parts[1].dropFirst().split(separator: ",")[0]) ?? 0
          new = Int(parts[2].dropFirst().split(separator: ",")[0]) ?? 0
        }
        n += 1
        files[i].lines.append(DiffLine(id: n, kind: 3, old: 0, new: 0, text: line))
      } else if !inHunk {
        // A deleted binary file stays "Deleted": that it is gone matters more than what it was.
        if line.hasPrefix("Binary files") { if files[i].note != "Deleted" { files[i].note = "Binary file" } }
        else if line.hasPrefix("rename from ") { files[i].note = "Renamed from " + line.dropFirst(12) }
        else if line.hasPrefix("deleted file") { files[i].note = "Deleted" }
        else if line.hasPrefix("new file") { files[i].note = "New file" }
      } else if !line.hasPrefix("\\") {
        n += 1
        // A line no person reads to the end: keep the page light.
        let text = line.count > 600 ? String(line.dropFirst().prefix(600)) + " …" : String(line.dropFirst())
        let rich = files[i].lines.count < 3000 ? lang.map { Syntax.paint(text, $0) } : nil
        if line.hasPrefix("+") { files[i].adds += 1; files[i].lines.append(DiffLine(id: n, kind: 1, old: 0, new: new, text: text, rich: rich)); new += 1 }
        else if line.hasPrefix("-") { files[i].dels += 1; files[i].lines.append(DiffLine(id: n, kind: 2, old: old, new: 0, text: text, rich: rich)); old += 1 }
        else { files[i].lines.append(DiffLine(id: n, kind: 0, old: old, new: new, text: text, rich: rich)); old += 1; new += 1 }
      }
    }
    for i in files.indices where files[i].lines.count < 3000 { Words.mark(&files[i].lines) }
    for i in files.indices { files[i].pairs = pair(files[i].lines) }
    return files
  }

  /// Lines taken out sit beside the lines put in their place; a line both sides share sits on both.
  static func pair(_ lines: [DiffLine]) -> [Pair] {
    var out: [Pair] = []
    var gone: [DiffLine] = [], came: [DiffLine] = []
    func flush() {
      for k in 0..<max(gone.count, came.count) {
        let l = k < gone.count ? gone[k] : nil, r = k < came.count ? came[k] : nil
        out.append(Pair(id: (r ?? l)!.id, left: l, right: r))
      }
      gone = []; came = []
    }
    for l in lines {
      switch l.kind {
      case 2: if !came.isEmpty { flush() }; gone.append(l)
      case 1: came.append(l)
      default: flush(); out.append(Pair(id: l.id, left: l, right: l.kind == 3 ? nil : l))
      }
    }
    flush()
    return out
  }
}

private let merged = Color(red: 0.72, green: 0.48, blue: 0.98)

/// The title bar while a pull request is open: back on the left, what you can do with it on the right.
struct DetailBar: View {
  @ObservedObject var store: PRStore
  @ObservedObject var pages: Pages
  @ObservedObject var writers = Writers.shared
  let opened: Opened
  /// On the full screen desk the list is still there, so this closes the pull request with a cross, not a way back.
  var desk = false

  var body: some View {
    let pr = store.find(opened.id)
    let url = store.details[opened.id]?.url ?? pr?.url ?? store.closed.first { $0.id == opened.id }?.url ?? ""
    HStack(spacing: z(8)) {
      Button { store.opened = nil } label: {
        HStack(spacing: z(4)) {
          Image(systemName: desk ? "xmark" : "chevron.left").font(.system(size: Zoom.s * 11, weight: .bold))
          if !desk { Text("PRs").font(.system(size: Zoom.s * 12, weight: .semibold)) }
        }
        .padding(.horizontal, desk ? z(8) : z(10)).frame(height: z(26))
        .glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
      }
      .buttonStyle(.plain).help(desk ? "Close (Esc)" : "Back to the list (Esc or ⌘[)").keyHint(desk ? nil : "⌘[")
      Text((Repos.many ? Repos.short(Repos.repo(of: opened.id)) + " " : "") + "#\(String(Repos.number(of: opened.id)))").font(.system(size: Zoom.s * 13, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.secondary).allowsHitTesting(false)
      if store.detailBusy.contains(opened.id) { ProgressView().controlSize(.small).scaleEffect(0.7) }
      Spacer()
      if let w = writers.byPR[opened.id] { WriterPill(store: store, id: opened.id, session: w) }
      else if let chats = store.chats[opened.id], !chats.isEmpty { ChatButton(chats: chats, size: 26, glass: true) }
      if let pr {
        bar("paperplane.fill", "Send the link to Slack") { store.sendToSlack(pr) }
        if pr.ask == nil { bar("xmark", "Close the pull request") { store.close(pr) } }
      }
      bar("link", "Copy the link") {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string)
        Feel.play(.copied)
        store.flash("Link copied")
      }
      bar("safari", "Open on GitHub") { openLink(url) }
    }
  }

  private func bar(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: Zoom.s * 11, weight: .semibold))
        .frame(width: z(26), height: z(26)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
    }
    .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
  }
}

struct DetailView: View {
  @ObservedObject var store: PRStore
  @ObservedObject var pages: Pages
  @ObservedObject var rv = Reviewing.shared
  @ObservedObject var project = ProjectTree.shared
  @ObservedObject var runs = AgentRuns.shared
  let opened: Opened
  @StateObject private var tab: Box<DetailTab>
  @StateObject private var hiddenRuns = Box(Set<UUID>())
  @StateObject private var flipped = Box(Set<String>())  // files folded or unfolded by hand, by path
  @StateObject private var lit = Box<String?>(nil)
  @StateObject private var checkout = Box<(root: String, exact: Bool)?>(nil)  // this repository on this Mac
  @StateObject private var built = Box(0)  // how many comments and reviews are built so far
  @StateObject private var whole = Box(false)  // false for the first frame: only the top of a long description is drawn
  @StateObject private var width = Box<CGFloat>(0)
  @StateObject private var keys = Box<Any?>(nil)
  @StateObject private var shown = Box([String: [Int: Shown]]())  // per file: how much of each gap between changes is open
  @StateObject private var browse = Box<String?>(nil)  // a file of the project opened from the tree that this pull request did not change
  @StateObject private var findFile = Box(0)  // a new number puts the cursor in the tree's filter
  @StateObject private var looked = Box(false)  // the copy on this Mac was looked for
  @StateObject private var change = Box(-1)  // the change n and p last landed on
  private let home = WindowRef()

  init(store: PRStore, opened: Opened) {
    self.store = store
    self.pages = store.pages
    self.opened = opened
    _tab = StateObject(wrappedValue: Box(opened.tab))
  }

  private var id: Int { opened.id }
  private var pr: PR? { store.find(opened.id) }
  private var tint: Color { pr?.tint ?? Palette.colors[Palette.graphite].color }
  /// Your own pull request: GitHub lets you comment on it, not approve it.
  private var mine: Bool { (store.details[id]?.author ?? "").lowercased() == store.viewer.lowercased() || (pr != nil && pr?.ask == nil) }
  /// The files on screen: every change, or only the ones since your review.
  private func shown(_ d: PRDetail?, _ p: Parsed?) -> [DiffFile] {
    if rv.showsSince(id, pr, d), let s = rv.sinceFiles[id], !s.loading, s.note == nil { return s.files }
    return p?.files ?? []
  }
  private var repo: String { Repos.repo(of: id) }
  private var sha: String { store.details[id]?.headOid ?? "" }
  /// What the drawn lines were read from: the head commit, and whether only the changes since your review show.
  private var drawnFrom: String { sha + (rv.showsSince(id, pr, store.details[id]) ? "|since" : "") }
  private var local: String { checkout.v?.root ?? "" }
  private var treeKey: String { ProjectTree.key(repo, sha) }
  /// Reads the project's list of files, once the copy on this Mac was looked for, so git answers when it can.
  private func startProject() { if looked.v, tab.v == .files, !sha.isEmpty { project.load(repo, sha, local: local) } }

  /// The list of files stands at the side when the page is wide enough for it and the code.
  private var rail: Bool { tab.v == .files && width.v >= z(900) && store.details[id] != nil }
  private var canSplit: Bool { width.v - (rail ? z(270) : 0) >= z(760) }

  var body: some View {
    let d = store.details[opened.id]
    let p = store.parsed[opened.id]
    ScrollViewReader { proxy in
      HStack(spacing: 0) {
        if rail {
          let files = shown(d, p)
          ProjectRail(rv: rv, store: store, id: id, key: treeKey, files: files, d: d, notes: notes(d, files),
                      current: browse.v ?? files[safe: rv.cursor[id] ?? -1]?.path, focus: findFile) { open($0, files, proxy) }
            .frame(width: z(270))
          Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        }
        ScrollView(showsIndicators: true) {
          // Only the diff, thousands of lines of the same height, is built as it scrolls into view. The rest is built
          // whole: its blocks of text differ in height, and a lazy stack that guesses their heights scrolls past the end
          // into empty space when the guesses come out too big.
          Group {
            if tab.v == .files, d != nil {
              LazyVStack(alignment: .leading, spacing: z(8), pinnedViews: [.sectionHeaders]) { page(d, p, proxy) }
            } else {
              VStack(alignment: .leading, spacing: z(8)) { page(d, p, proxy) }
            }
          }
          // The code takes all the room there is. Everything else keeps a width that reads well, in the middle.
          .frame(maxWidth: tab.v == .files ? .infinity : z(860)).frame(maxWidth: .infinity)
          .padding(.horizontal, z(tab.v == .files ? 10 : 22)).padding(.bottom, z(10))
          .background(QuietScroller())
        }
        .coordinateSpace(name: "diff")
        // The file whose header is at the top is the one being read: the tree follows it.
        .onPreferenceChange(HeadTops.self) { tops in
          guard tab.v == .files, browse.v == nil else { return }
          let files = shown(store.details[id], store.parsed[id])
          guard let at = tops.filter({ $0.value <= z(60) }).max(by: { $0.value < $1.value })?.key,
                let i = files.firstIndex(where: { $0.path == at }), rv.cursor[id] != i else { return }
          rv.cursor[id] = i
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          VStack(spacing: z(6)) {
            if let run = runs.run(for: id), !hiddenRuns.v.contains(run.id) {
              AgentCard(run: run) { hiddenRuns.v.insert(run.id) }
            }
            if let d, d.state == "OPEN" {
              ReviewBar(rv: rv, store: store, id: id, d: d, files: p?.files ?? [], mine: mine) { tab.v = .files }
            }
          }
        }
      }
      .background(GeometryReader { g in Color.clear.onAppear { width.v = g.size.width }.onChange(of: g.size.width) { _, w in width.v = w } })
      .background(WindowReader(ref: home))
      .environment(\.pictureSet, p.map { p in
        var blocks: [MDBlock] = p.body
        for e in d?.events ?? [] { blocks += p.events[e.id] ?? [] }
        var all: [String] = []
        for b in blocks { if case .image(let u) = b.kind { all.append(u) } }
        let films = Set(self.pr?.videos ?? [])
        return all.filter(films.contains) + all.filter { !films.contains($0) }
      } ?? [])
      // A link to another pull request of this repository opens here, not in the browser.
      .environment(\.openURL, OpenURLAction { url in store.follow(url); return .handled })
      // A page read after it opened, or read again with new comments: build what is not there yet.
      .onChange(of: pages.details[opened.id]?.fetched) { buildRest(); rv.loadSince(store, id); startProject() }
      .onChange(of: tab.v) { startProject() }
      .onAppear {
        // Where this pull request's code is on this Mac: a worktree on its branch if there is one, else the main folder.
        let head = pages.details[opened.id]?.head ?? pr?.head ?? ""
        let repo = Repos.repo(of: opened.id)
        Task.detached(priority: .utility) {
          let main = await Config.localRepo(repo)
          let on = main.isEmpty ? nil : ([main] + Scan.worktrees(of: main)).first { Scan.branch(of: $0) == head }
          await MainActor.run {
            if !main.isEmpty { checkout.v = (on ?? main, on != nil) }
            looked.v = true
            startProject()
          }
        }
        // The first frame shows what fits on screen. The rest of a long description follows right after.
        DispatchQueue.main.async { whole.v = true }
        // Pictures: `--browse <path>` opens a file of the project, `--whole <path>` shows a changed file whole.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--browse"), args.count > i + 1 { browse.v = args[i + 1] }
        if let i = args.firstIndex(of: "--whole"), args.count > i + 1 { shown.v[args[i + 1]] = [-1: .all] }
        buildRest()
        rv.loadSince(store, id)
        listen(proxy)
        guard let key = opened.focus else { return }
        lit.v = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { proxy.scrollTo(key, anchor: .top) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { lit.v = nil }
      }
      .onDisappear { if let k = keys.v { NSEvent.removeMonitor(k); keys.v = nil } }
    }
  }

  // MARK: Keys

  /// The keys a reviewer keeps pressing, as on GitHub: j and k between files, v for viewed, and a few more.
  private func listen(_ proxy: ScrollViewProxy) {
    guard keys.v == nil else { return }
    keys.v = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      MainActor.assumeIsolated { key(e, proxy) } ? nil : e
    }
  }

  private func key(_ e: NSEvent, _ proxy: ScrollViewProxy) -> Bool {
    guard let w = home.window, e.window === w, w.isKeyWindow else { return false }
    // Command P finds a file of the project, as in every editor.
    // Only where the list of files can stand: on a narrow page there is nothing to type in, so the key is left alone.
    if e.modifierFlags.intersection([.command, .option, .control]) == .command, e.charactersIgnoringModifiers == "p", store.details[id] != nil, width.v >= z(900) {
      tab.v = .files; findFile.v += 1; return true
    }
    guard !typing(w) else { return false }
    if e.keyCode == 53, browse.v != nil { browse.v = nil; return true }  // Escape: back to all the changes
    guard e.modifierFlags.intersection([.command, .option, .control]).isEmpty, let ch = e.charactersIgnoringModifiers else { return false }
    let d = store.details[id], p = store.parsed[id]
    let files = shown(d, p)
    let cur = rv.cursor[id] ?? -1
    switch ch {
    case "f": tab.v = .files
    case "c": tab.v = .talk
    case "r": if d?.state == "OPEN" { withAnimation(.snappy(duration: 0.22)) { rv.finishing = rv.finishing == id ? nil : id } }
    case "j" where tab.v == .files: go(min(files.count - 1, cur + 1), files, proxy)
    case "k" where tab.v == .files: go(max(0, cur - 1), files, proxy)
    case "v" where tab.v == .files:
      let i = max(0, cur)
      guard files.indices.contains(i) else { return false }
      let was = rv.state(id, files[i].path, d) == "VIEWED"
      rv.toggleViewed(store, id, files[i].path)
      if !was { go(min(files.count - 1, i + 1), files, proxy) }
    case "x" where tab.v == .files:
      guard files.indices.contains(cur) else { return false }
      flipped.v.formSymmetricDifference([files[cur].path])
    case "s" where tab.v == .files && rv.canSince(d): rv.since[id] = !rv.showsSince(id, pr, d)
    case "u" where tab.v == .files && canSplit: rv.split.toggle()
    case "n" where tab.v == .files: step(1, files, proxy)
    case "p" where tab.v == .files: step(-1, files, proxy)
    case "t" where rail: findFile.v += 1
    default: return false
    }
    return true
  }

  private func go(_ i: Int, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    guard files.indices.contains(i) else { return }
    if tab.v != .files { tab.v = .files }
    rv.cursor[id] = i
    withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("file:" + files[i].path, anchor: .top) }
  }

  /// A file picked in the tree: a changed one scrolls into view among the changes, any other opens on its own to read.
  private func open(_ path: String, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    if let i = files.firstIndex(where: { $0.path == path }) {
      let back = browse.v != nil
      browse.v = nil
      if back { DispatchQueue.main.async { go(i, files, proxy) } } else { go(i, files, proxy) }
    } else {
      browse.v = path
      Task { _ = await project.text(repo, sha, path, local: local) }
      DispatchQueue.main.async { proxy.scrollTo("browse", anchor: .top) }
    }
  }

  /// The next or the previous change, across every file, round to the first after the last. A folded file opens.
  private func step(_ by: Int, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    if browse.v != nil { browse.v = nil }
    var all: [(file: Int, key: String)] = []
    for (i, f) in files.enumerated() {
      let dr = DrawnCache.shared.get(id, drawnFrom, f, project.cached(repo, sha, f.path), shown.v[f.path] ?? [:])
      for l in dr.lines where dr.starts.contains(l.id) { all.append((i, "chg:\(f.path):\(l.id)")) }
    }
    guard !all.isEmpty else { return }
    let next = change.v < 0 ? (by > 0 ? 0 : all.count - 1) : (change.v + by + all.count) % all.count
    change.v = next
    let t = all[next]
    rv.cursor[id] = t.file
    if !isOpen(files[t.file], store.details[id]) { flipped.v.formSymmetricDifference([files[t.file].path]) }
    DispatchQueue.main.async { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(t.key, anchor: .center) } }
  }

  /// Shows more of a gap between two changes, reading the file first when it is not read yet.
  private func reveal(_ f: DiffFile, _ g: Gap, up: Bool?, all: Bool) {
    let path = f.path
    func apply() {
      var m = shown.v[path] ?? [:]
      var s = m[g.gap] ?? Shown()
      if all || up == nil { s = Shown.all } else if up == true { s.bottom += Shown.step } else { s.top += Shown.step }
      m[g.gap] = s
      withAnimation(.snappy(duration: 0.2)) { shown.v[path] = m }
    }
    if project.cached(repo, sha, path) != nil { apply(); return }
    Task { if await project.text(repo, sha, path, local: local) != nil { apply() } else { store.flash("This file could not be read") } }
  }

  /// The whole file with its changes in place, or back to only the changes.
  private func wholeFile(_ f: DiffFile) {
    if shown.v[f.path]?[-1] != nil { withAnimation(.snappy(duration: 0.2)) { shown.v[f.path] = nil }; return }
    Task {
      guard await project.text(repo, sha, f.path, local: local) != nil else { store.flash("This file could not be read"); return }
      withAnimation(.snappy(duration: 0.2)) { shown.v[f.path] = [-1: .all] }
    }
  }

  /// Adds the remaining comments and reviews, three per frame, until all are there. A review to land on is built at once.
  private func buildRest() {
    guard let d = pages.details[opened.id] else { return }
    if let key = opened.focus, let i = d.events.firstIndex(where: { $0.key == key }) { built.v = max(built.v, i + 1) }
    func more() {
      guard built.v < d.events.count else { return }
      DispatchQueue.main.async { built.v = min(d.events.count, built.v + 3); more() }
    }
    more()
  }

  @ViewBuilder private func page(_ d: PRDetail?, _ p: Parsed?, _ proxy: ScrollViewProxy) -> some View {
    // On the code the page is the code: the title shrinks to one line, and the big step waits on the other tabs.
    if tab.v == .files, d != nil {
      Text(pr?.title ?? d.map { store.clean($0.title) } ?? "").font(.system(size: Zoom.s * 17, weight: .bold, design: .rounded)).lineLimit(1)
        .padding(.horizontal, z(6)).padding(.top, z(4)).padding(.bottom, z(4))
    } else {
      DetailHead(store: store, id: opened.id, pr: pr, d: d, tint: tint)
    }
    if let d, let p {
      tabs(d)
      switch tab.v {
      case .talk: talk(d, p)
      case .commits: commits(d)
      case .checks: checks(d)
      case .files: files(d, p, proxy)
      }
    } else {
      Text("Reading the pull request").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity).padding(.vertical, z(40))
    }
  }

  // MARK: Tabs

  private func tabs(_ d: PRDetail) -> some View {
    let failed = d.checks.filter { $0.rank == 0 }.count
    return HStack(spacing: z(6)) {
      ForEach(DetailTab.allCases, id: \.self) { t in
        let count = t == .talk ? d.events.count : (t == .commits ? d.commitCount : (t == .checks ? d.checks.count : (store.parsed[id]?.files.count).map { max($0, d.changedFiles) } ?? d.changedFiles))
        Button { tab.v = t } label: {
          HStack(spacing: z(5)) {
            Text(t.rawValue).font(.system(size: Zoom.s * 12, weight: .semibold))
            if count > 0 { Text("\(count)").font(.system(size: Zoom.s * 11, weight: .medium).monospacedDigit()).opacity(0.6) }
            if t == .checks, failed > 0 { Circle().fill(Status.blocked.color).frame(width: z(6), height: z(6)) }
          }
          .padding(.horizontal, z(12)).frame(height: z(28))
          .foregroundStyle(tab.v == t ? Color.primary : Color.secondary)
          .background(Capsule().fill(tab.v == t ? tint.opacity(0.32) : Color.clear))
          .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(t == .files ? "Files changed (f)" : t == .talk ? "Conversation (c)" : t.rawValue)
      }
      Spacer(minLength: z(0))
    }
    .padding(z(4))
    .plate(Capsule())
  }

  // MARK: Conversation

  @ViewBuilder private func talk(_ d: PRDetail, _ p: Parsed) -> some View {
    Card {
      VStack(alignment: .leading, spacing: z(10)) {
        Byline(author: d.author, words: "opened this " + agoWords(d.createdAt))
        if p.body.isEmpty { Text("No description").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary) } else { MarkdownView(blocks: whole.v ? p.body : Array(p.body.prefix(6))) }
      }
      .padding(z(12))
    }
    // The first cards come with the first frame, the rest a few at a time on the frames after, so the page opens
    // at once and is still built whole: no guessed heights, no empty space at the end.
    ForEach(d.events.prefix(built.v)) { e in
      EventCard(event: e, round: pr?.rounds.first { $0.key == e.key }, parsed: p, lit: lit.v == e.key, act: d.state == "OPEN" ? ThreadAct(store: store, id: id) : nil).id(e.key)
    }
    if built.v >= d.events.count, d.state == "OPEN" { CommentBox(store: store, id: opened.id) }
  }

  // MARK: Commits

  @ViewBuilder private func commits(_ d: PRDetail) -> some View {
    Card {
      ForEach(d.commits.reversed()) { c in
        TapRow(action: { openLink(d.url + "/commits/" + c.id) }) {
          Circle().fill(c.state == "SUCCESS" ? Status.approved.color : (c.state == "FAILURE" || c.state == "ERROR" ? Status.blocked.color : Color.secondary.opacity(0.5)))
            .frame(width: z(7), height: z(7)).frame(width: z(18))
          Text(String(c.id.prefix(7))).font(.system(size: Zoom.s * 11, design: .monospaced)).foregroundStyle(.secondary)
          Text(c.message).font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1)
          if d.myLastOid == c.id { Text("You reviewed this").font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(Ask.new.color).fixedSize() }
          Spacer(minLength: z(8))
          Text(c.author + ", " + agoWords(c.at)).font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).fixedSize()
        }
      }
      if d.commitCount > d.commits.count {
        Text("The newest \(d.commits.count) of \(d.commitCount)").font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).padding(.vertical, z(8))
      }
    }
  }

  // MARK: Checks

  @ViewBuilder private func checks(_ d: PRDetail) -> some View {
    if d.checks.isEmpty {
      Card { Text("No checks ran on the newest commit").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).padding(.vertical, z(14)) }
    } else {
      // GitHub Actions runs whose jobs failed can run those jobs again from here.
      let runs = Set(d.checks.filter { $0.rank == 0 }.compactMap { c -> String? in
        guard let r = c.url.range(of: "/actions/runs/") else { return nil }
        return String(c.url[r.upperBound...].prefix { $0.isNumber })
      }.filter { !$0.isEmpty })
      if !runs.isEmpty {
        HStack {
          Spacer()
          Button {
            Task {
              var ok = true
              for r in runs { ok = await GitHub.rerunFailed(Repos.repo(of: id), run: r) && ok }
              store.flash(ok ? "Running the failed jobs again" : "GitHub did not start them again")
              if ok { Feel.play(.sent) }
            }
          } label: {
            Label("Run failed jobs again", systemImage: "arrow.clockwise").font(.system(size: Zoom.s * 11, weight: .semibold))
              .padding(.horizontal, z(11)).frame(height: z(26)).foregroundStyle(.primary)
              .glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
          }
          .buttonStyle(.plain)
        }
      }
      Card {
        ForEach(d.checks) { c in
          TapRow(action: { if !c.url.isEmpty { openLink(c.url) } }) {
            Image(systemName: ["xmark.circle.fill", "clock.fill", "checkmark.circle.fill", "minus.circle"][c.rank])
              .font(.system(size: Zoom.s * 12)).frame(width: z(18))
              .foregroundStyle([Status.blocked.color, Status.waiting.color, Status.approved.color, Color.secondary][c.rank])
            Text(c.name).font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: z(8))
            Text(["Failed", "Running", "Passed", "Skipped"][c.rank] + (c.seconds.map { $0 >= 60 ? " in \($0 / 60)m \($0 % 60)s" : " in \($0)s" } ?? ""))
              .font(.system(size: Zoom.s * 11).monospacedDigit()).foregroundStyle(.secondary).fixedSize()
          }
        }
      }
    }
  }

  // MARK: Files

  /// Comments by path: the threads on the code, and yours that wait.
  private func notes(_ d: PRDetail?, _ files: [DiffFile]) -> [String: Int] {
    var n: [String: Int] = [:]
    for e in d?.events ?? [] { for t in e.threads where !t.outdated { n[t.path, default: 0] += t.notes.count } }
    for x in rv.drafts[id] ?? [] { n[x.path, default: 0] += 1 }
    return n
  }

  @ViewBuilder private func files(_ d: PRDetail, _ p: Parsed, _ proxy: ScrollViewProxy) -> some View {
    if let path = browse.v { browsing(path) } else { changes(d, p, proxy) }
  }

  /// One file of the project that this pull request did not change, whole, to read around the changes.
  @ViewBuilder private func browsing(_ path: String) -> some View {
    let text = project.cached(repo, sha, path)
    HStack(spacing: z(8)) {
      Button { browse.v = nil } label: {
        Label("All changes", systemImage: "chevron.left").font(.system(size: Zoom.s * 11.5, weight: .semibold))
          .padding(.horizontal, z(10)).frame(height: z(24)).glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
      }
      .buttonStyle(.plain).help("Back to the changes (Escape)")
      Spacer()
    }
    .padding(.horizontal, z(6)).id("browse")
    let f = DiffFile(id: -1, path: path, note: "Not changed in this pull request",
                     lines: (text ?? []).enumerated().map { i, t in DiffLine(id: i + 1, kind: 0, old: i + 1, new: i + 1, text: t, rich: (text?.count ?? 0) < 20000 ? Syntax.lang(path).map { Syntax.paint(t, $0) } : nil) })
    Section {
      if text == nil {
        HStack(spacing: z(8)) { ProgressView().controlSize(.small).scaleEffect(0.7); Text("Reading the file").foregroundStyle(.secondary) }
          .font(.system(size: Zoom.s * 12)).frame(maxWidth: .infinity).padding(.vertical, z(30))
      } else if text?.isEmpty == true {
        Text("This file is empty").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, z(30))
      } else {
        ForEach(f.lines) { l in DiffRow(line: l, one: true) }
      }
    } header: {
      FileHead(file: f, open: true, edit: checkout.v.flatMap { home in Editors.current.map { ed in { Editors.open(home.root + "/" + path, in: ed) } } }) {}
    }
  }

  @ViewBuilder private func changes(_ d: PRDetail, _ p: Parsed, _ proxy: ScrollViewProxy) -> some View {
    let list = shown(d, p)
    let since = rv.showsSince(id, pr, d)
    let split = rv.split && canSplit
    let done = rv.viewedCount(id, p.files, d)
    let cur = rv.cursor[id] ?? -1
    HStack(spacing: z(8)) {
      ViewedRing(done: done, total: p.files.count, size: 15)
      Text("\(done) of \(p.files.count) viewed").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit())
      Text("+\(d.additions)").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(Status.approved.color)
      Text("−\(d.deletions)").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(Status.blocked.color)
      Spacer(minLength: z(4))
      if !rail, !list.isEmpty {
        Menu {
          ForEach(Array(list.enumerated()), id: \.element.id) { i, f in
            Button((rv.state(id, f.path, d) == "VIEWED" ? "✓ " : "") + f.path) { go(i, list, proxy) }
          }
        } label: { Image(systemName: "list.bullet").font(.system(size: Zoom.s * 11.5, weight: .semibold)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary).help("Go to a file (j and k step through them)")
      }
      if canSplit {
        ToolIcon(icon: "rectangle.split.2x1", on: split, help: split ? "One column (u)" : "Side by side (u)") { rv.split.toggle() }
      }
      if !list.isEmpty {
        let allShut = list.allSatisfy { !isOpen($0, d) }
        ToolIcon(icon: allShut ? "arrow.up.and.down.text.horizontal" : "arrow.down.and.line.horizontal.and.arrow.up", help: allShut ? "Unfold all" : "Fold all") {
          let want = list.filter { isOpen($0, d) == allShut }.map(\.path)
          flipped.v.formSymmetricDifference(want)
        }
      }
      if let home = checkout.v, let ed = Editors.current {
        Button { Editors.open(home.root, in: ed) } label: {
          Label("Open in \(ed.name)", systemImage: "chevron.left.forwardslash.chevron.right").font(.system(size: Zoom.s * 11, weight: .semibold))
            .padding(.horizontal, z(10)).frame(height: z(24)).foregroundStyle(.primary)
            .glass(Capsule(), plain: Color.primary.opacity(0.13)).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(home.exact ? "Open \(home.root)" : "Opens \(home.root). It is on another branch than this pull request.")
        .contextMenu { ForEach(Editors.installed, id: \.id) { e in Button(e.name) { Editors.choose(e); Editors.open(home.root, in: e) } } }
      }
    }
    .padding(.horizontal, z(8)).padding(.top, z(2))
    if rv.canSince(d) {
      HStack(spacing: z(8)) {
        TwoWay(left: "All changes", right: "Since your review", on: since) { rv.since[id] = $0 }
        if since, let s = rv.sinceFiles[id] {
          if s.loading { ProgressView().controlSize(.small).scaleEffect(0.6) }
          else if s.note == nil {
            Text("\(s.files.count == 1 ? "1 file" : "\(s.files.count) files") changed after you reviewed \(d.myLastAt.map(agoWords) ?? "")")
              .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
          }
        }
        Spacer()
      }
      .padding(.horizontal, z(6))
      if since, let note = rv.sinceFiles[id]?.note {
        Text(note).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).padding(.horizontal, z(8))
      }
    }
    if let note = d.diffNote {
      Card { Text(note).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).padding(.vertical, z(14)) }
    }
    let threads = d.events.flatMap(\.threads).filter { !$0.outdated }
    let drafts = rv.drafts[id] ?? []
    let box = rv.spot[id]
    ForEach(Array(list.enumerated()), id: \.element.id) { i, f in
      let state = rv.state(id, f.path, d)
      let fileThreads = threads.filter { $0.path == f.path }
      let fileDrafts = drafts.filter { $0.path == f.path }
      let fileBox = box?.path == f.path ? box : nil
      Section {
        if isOpen(f, d) { code(f, i, p, split: split, threads: fileThreads, drafts: fileDrafts, box: fileBox) }
      } header: {
        head(f, i, d, state: state, notes: fileThreads.reduce(0) { $0 + $1.notes.count } + fileDrafts.count, current: i == cur)
      }
    }
    if since, let s = rv.sinceFiles[id], !s.loading, s.note == nil, s.files.isEmpty {
      Card { Text("Nothing changed in the files since your review").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).padding(.vertical, z(14)) }
    }
  }

  /// A file's header: it stays at the top while its lines scroll under it.
  private func head(_ f: DiffFile, _ i: Int, _ d: PRDetail, state: String, notes: Int, current: Bool) -> some View {
    let edit: (() -> Void)? = checkout.v.flatMap { home in
      guard let ed = Editors.current, f.note != "Deleted" else { return nil }
      let line = f.lines.first { $0.kind == 1 }?.new ?? f.lines.first { $0.new > 0 }?.new
      return { Editors.open(home.root + "/" + f.path, line: line, in: ed) }
    }
    let partial = !["Deleted", "Binary file", "New file"].contains(f.note)
    return FileHead(file: f, open: isOpen(f, d), state: state, notes: notes, current: current,
                    viewed: { rv.toggleViewed(store, id, f.path); if state != "VIEWED" { flipped.v.remove(f.path) } },
                    edit: edit, whole: partial ? shown.v[f.path]?[-1] != nil : nil, showWhole: { wholeFile(f) }) {
      rv.cursor[id] = i; flipped.v.formSymmetricDifference([f.path])
    }
    .background(GeometryReader { g in Color.clear.preference(key: HeadTops.self, value: [f.path: g.frame(in: .named("diff")).minY]) })
    .id("file:" + f.path)
  }

  @ViewBuilder private func code(_ f: DiffFile, _ i: Int, _ p: Parsed, split: Bool, threads: [PRDetail.Thread], drafts: [Draft], box: Spot?) -> some View {
    let dr = DrawnCache.shared.get(id, drawnFrom, f, project.cached(repo, sha, f.path), shown.v[f.path] ?? [:])
    if split {
      ForEach(dr.pairs) { pair in
        if let l = pair.left, l.kind == 4 {
          FoldRow(line: l) { up, all in reveal(f, l.fold!, up: up, all: all) }
        } else {
          SplitRow(pair: pair, picked: { side, n in pickedLine(box, side, n) }) { side, line, shift in
            rv.cursor[id] = i
            rv.pick(id, f, line, side: side, shift: shift)
          }
          .id(dr.starts.contains(pair.right?.id ?? 0) || dr.starts.contains(pair.left?.id ?? 0) ? "chg:\(f.path):\(pair.left?.kind == 2 ? pair.left!.id : pair.right?.id ?? pair.id)" : "row:\(f.path):\(pair.id)")
        }
        if let m = mark(pair, threads, drafts, box) {
          LineNotes(rv: rv, store: store, id: id, file: f, threads: on(threads, m.side, m.line), drafts: on(drafts, m.side, m.line), box: at(box, m.side, m.line), parsed: p)
        }
      }
    } else {
      ForEach(dr.lines) { l in
        let side = l.kind == 2 ? "LEFT" : "RIGHT"
        if l.kind == 4 {
          FoldRow(line: l) { up, all in reveal(f, l.fold!, up: up, all: all) }
        } else {
          DiffRow(line: l, picked: l.kind != 3 && pickedLine(box, side, side == "LEFT" ? l.old : l.new)) { shift in
            rv.cursor[id] = i
            rv.pick(id, f, l, side: side, shift: shift)
          }
          .id(dr.starts.contains(l.id) ? "chg:\(f.path):\(l.id)" : "row:\(f.path):\(l.id)")
        }
        if l.kind < 3, has(threads, drafts, box, side: side, line: l) {
          LineNotes(rv: rv, store: store, id: id, file: f, threads: on(threads, side, l), drafts: on(drafts, side, l), box: at(box, side, l), parsed: p)
        }
      }
    }
  }

  /// The side of a side by side row that has comments under it. A line both sides share counts once, as the new one.
  private func mark(_ pair: Pair, _ ts: [PRDetail.Thread], _ xs: [Draft], _ box: Spot?) -> (side: String, line: DiffLine)? {
    if let r = pair.right, r.kind != 3, has(ts, xs, box, side: "RIGHT", line: r) { return ("RIGHT", r) }
    if let l = pair.left, l.kind == 2, has(ts, xs, box, side: "LEFT", line: l) { return ("LEFT", l) }
    return nil
  }

  private func lineNo(_ side: String, _ l: DiffLine) -> Int { side == "LEFT" ? l.old : l.new }
  private func pickedLine(_ box: Spot?, _ side: String, _ n: Int) -> Bool {
    guard let box, box.side == side, n > 0 else { return false }
    return n >= (box.start ?? box.line) && n <= box.line
  }
  private func on(_ ts: [PRDetail.Thread], _ side: String, _ l: DiffLine) -> [PRDetail.Thread] {
    ts.filter { ($0.side ?? "RIGHT") == side && $0.line == lineNo(side, l) }
  }
  private func on(_ xs: [Draft], _ side: String, _ l: DiffLine) -> [Draft] { xs.filter { $0.side == side && $0.line == lineNo(side, l) } }
  private func at(_ box: Spot?, _ side: String, _ l: DiffLine) -> Spot? { box.flatMap { $0.side == side && $0.line == lineNo(side, l) ? $0 : nil } }
  private func has(_ ts: [PRDetail.Thread], _ xs: [Draft], _ box: Spot?, side: String, line l: DiffLine) -> Bool {
    !on(ts, side, l).isEmpty || !on(xs, side, l).isEmpty || at(box, side, l) != nil
  }

  /// Folded when it is long or made by a machine, or when you have viewed it. A click turns that around.
  private func isOpen(_ f: DiffFile, _ d: PRDetail?) -> Bool {
    let shut = f.folded || rv.state(id, f.path, d) == "VIEWED"
    return shut == flipped.v.contains(f.path)
  }
}

/// A row in a card that does something when clicked.
struct TapRow<Content: View>: View {
  let action: () -> Void
  @ViewBuilder var content: Content
  @StateObject private var h = Box(false)

  var body: some View {
    HStack(spacing: z(8)) { content }
      .padding(.horizontal, z(8)).frame(height: z(30))
      .background(RoundedRectangle(cornerRadius: z(8)).fill(Color.primary.opacity(h.v ? 0.07 : 0)))
      .contentShape(Rectangle())
      .onHover { Hover.set(h, $0) }
      .onTapGesture(perform: action)
  }
}

struct Byline: View {
  let author: String
  let words: String

  var body: some View {
    HStack(spacing: z(7)) {
      Text(String(author.prefix(1)).uppercased()).font(.system(size: Zoom.s * 10, weight: .bold, design: .rounded)).foregroundStyle(.white)
        .frame(width: z(20), height: z(20))
        .background(Circle().fill(Palette.colors[abs(author.hashValue) % Palette.graphite].color.gradient))
      Text(author).font(.system(size: Zoom.s * 12.5, weight: .semibold))
      Text(words).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
    }
  }
}

/// The top of the page: state, title, where it sits in its stack, and what can be done now.
struct DetailHead: View {
  @ObservedObject var store: PRStore
  let id: Int
  let pr: PR?
  let d: PRDetail?
  let tint: Color
  @StateObject private var open = Box(false)

  private var state: (label: String, color: Color, icon: String) {
    if d?.state == "MERGED" { return ("Merged", merged, "arrow.triangle.merge") }
    if d?.state == "CLOSED" { return ("Closed", .gray, "xmark") }
    guard let pr else { return ("Open", .gray, "circle") }
    if pr.isDraft { return ("Draft", .gray, "pencil") }
    if let a = pr.ask, a != .team { return (a.label, a.color, a.icon) }
    let label = [Status.approved: "Approved", .waiting: "Needs only the yes", .blocked: "Not ready", .unreviewed: "No review yet", .checking: "Checking"][pr.status] ?? ""
    return (label, pr.status.color, pr.status.icon)
  }

  /// What the state line says: the reason when there is one, or else where it stands.
  private var words: String {
    guard let pr, d?.state != "MERGED", d?.state != "CLOSED" else { return state.label }
    if pr.conflicting { return "Conflicts with \(pr.base)" }
    if pr.ciFailed { return "Checks failed" }
    if pr.status == .blocked, store.sentBack(pr.id) >= Proof.rounds, store.relayed["\(pr.id)|\(pr.rounds.last?.key ?? "")"] == nil {
      return "Went back to its agent \(Proof.rounds) times. Your call"
    }
    if !pr.note.isEmpty, pr.status == .waiting || pr.status == .blocked { return pr.note }
    if pr.canMerge { return "Approved. Ready to merge" }
    if pr.status == .approved, pr.held, pr.ask == nil { return pr.heldWhy }
    return state.label
  }

  var body: some View {
    let title = pr?.title ?? d.map { store.clean($0.title) } ?? store.closed.first { $0.id == id }?.title ?? ""
    let live = pr != nil && d?.state != "MERGED" && d?.state != "CLOSED"
    VStack(alignment: .leading, spacing: z(14)) {
      Text(title).font(.system(size: Zoom.s * 26, weight: .bold, design: .rounded)).lineSpacing(1)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      if d != nil || pr != nil { HeadMeta(pr: pr, d: d).padding(.top, z(-6)) }
      // One line: where it stands. The color is the state's own.
      HStack(spacing: z(8)) {
        Circle().fill(pr?.conflicting == true || pr?.ciFailed == true ? Status.blocked.color : state.color).frame(width: z(9), height: z(9))
        Text(words).font(.system(size: Zoom.s * 14, weight: .medium)).foregroundStyle(.secondary).lineLimit(2)
      }
      if let pr, live {
        HStack(spacing: z(10)) {
          next(pr)
          Spacer(minLength: 0)
        }
        .padding(.top, z(2))
        if pr.kind == .stack { StackStrip(store: store, pr: pr) }
        // What there is to know before a merge, on the left; who reviews it and its labels beside it.
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: z(32)) { board(pr); SideFacts(pr: pr, d: d).frame(width: z(230), alignment: .leading) }
          VStack(alignment: .leading, spacing: z(14)) { board(pr); SideFacts(pr: pr, d: d) }
        }
        .padding(.top, z(4))
      }
      more
    }
    .padding(.horizontal, z(6)).padding(.top, z(4)).padding(.bottom, z(10))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func board(_ pr: PR) -> some View {
    VStack(alignment: .leading, spacing: z(10)) {
      if let proof = store.proof(pr.id) { ProofCard(store: store, id: pr.id, proof: proof) }
      MergeBoard(pr: pr, d: d).frame(maxWidth: z(520))
      if let since = sinceWords {
        Label(since, systemImage: "clock.arrow.circlepath").font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.secondary)
          .padding(.leading, z(4))
      }
    }
  }

  /// What came after your last review: new commits and new words from others. Only when Perch knows when that was.
  private var sinceWords: String? {
    guard let d, let at = d.myLastAt else { return nil }
    let me = store.viewer.lowercased()
    let commits = d.commits.filter { $0.at > at }.count
    let words = d.events.filter { $0.at > at && $0.author.lowercased() != me && !$0.body.isEmpty }.count
      + d.events.flatMap(\.threads).flatMap(\.notes).filter { $0.at > at && $0.author.lowercased() != me }.count
    var parts: [String] = []
    if commits > 0 { parts.append(commits == 1 ? "1 new commit" : "\(commits) new commits") }
    if words > 0 { parts.append(words == 1 ? "1 comment" : "\(words) comments") }
    return parts.isEmpty ? nil : "Since your review: " + parts.joined(separator: ", ")
  }

  /// The one next step, big. Everything else there is to do with a pull request is in the bar above and the tabs below.
  @ViewBuilder private func next(_ pr: PR) -> some View {
    if store.merged.contains(pr.id) {
      MergedPill()
    } else if pr.canMerge || (store.merging[pr.id] != nil && !pr.inStack) {
      let look = MergeLook.of(store.merging[pr.id], oneWay: store.proof(pr.id)?.oneWay != nil)
      BigButton(title: look.title, icon: look.icon, color: look.color, busy: look.busy) { store.merge(pr) }.help(look.help)
    } else if pr.conflicting, pr.ask == nil {
      BigButton(title: "Resolve conflicts", icon: "arrow.triangle.merge", color: Status.blocked.color) { store.openClash(pr) }
    } else if let a = pr.ask, a.yours {
      BigButton(title: "Review the files", icon: "eye.fill", color: a.color) { store.open(pr.id, tab: .files) }
    } else if pr.ciFailed {
      BigButton(title: "See the checks", icon: "xmark.octagon.fill", color: Status.blocked.color) { store.open(pr.id, tab: .checks) }
    } else if pr.ask == nil, pr.status == .blocked {
      if let at = store.relayed["\(pr.id)|\(pr.rounds.last?.key ?? "")"] {
        Label("Sent back \(agoWords(at))", systemImage: "checkmark.bubble.fill").font(.system(size: Zoom.s * 13, weight: .medium)).foregroundStyle(.secondary)
          .help("Perch handed this review to the agent that wrote the pull request. It takes it from there.")
      } else if store.sentBack(pr.id) >= Proof.rounds, !store.relaying.contains(pr.id) {
        // The loop stopped by itself: it is yours now, to take over or close.
        BigButton(title: "Close", icon: "xmark", color: nil) { store.close(pr) }
      } else {
        BigButton(title: store.relaying.contains(pr.id) ? "Sending" : "Send back to the agent", icon: "bubble.left.and.text.bubble.right.fill", busy: store.relaying.contains(pr.id)) { store.relay(pr) }
      }
    } else if pr.ask == nil, pr.pendingSince != nil, pr.sentAt == nil {
      BigButton(title: "Send for review", icon: "paperplane.fill", color: nil) { store.sendToSlack(pr) }
    }
  }

  /// The rest of what is known about it, folded away: the branches, the size, who reviews it and every review so far.
  @ViewBuilder private var more: some View {
    if d != nil || pr != nil {
      VStack(alignment: .leading, spacing: z(10)) {
        Button { Feel.play(.step); withAnimation(.snappy(duration: 0.2)) { open.v.toggle() } } label: {
          HStack(spacing: z(5)) {
            Image(systemName: "chevron.right").font(.system(size: Zoom.s * 8.5, weight: .bold)).rotationEffect(.degrees(open.v ? 90 : 0))
            Text("Details").font(.system(size: Zoom.s * 12.5, weight: .medium))
          }
          .foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.v {
          VStack(alignment: .leading, spacing: z(10)) {
            if let d, d.commitCount > 0 {
              Text(d.commitCount == 1 ? "1 commit" : "\(d.commitCount) commits").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
            }
            if let line = pr?.short, !line.isEmpty { Text(line).font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            // A closed pull request has no review area above: its reviewers show here.
            if pr == nil, let r = d?.reviewers, !r.isEmpty { ScrollView(.horizontal, showsIndicators: false) { ReviewersRow(reviewers: r) } }
            if let pr, !pr.rounds.isEmpty || pr.pendingSince != nil {
              ScrollView(.horizontal, showsIndicators: false) { RoundsStrip(pr: pr, store: store, all: true) }.defaultScrollAnchor(.trailing)
            }
          }
          .transition(.opacity)
        }
      }
    }
  }
}

/// The other pull requests of the same stack, as the numbered dots from the list. A click moves to that one.
struct StackStrip: View {
  @ObservedObject var store: PRStore
  let pr: PR

  var body: some View {
    let mates = store.list(of: pr).filter { $0.group == pr.group }
    HStack(spacing: z(6)) {
      Text(pr.groupName).font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.secondary)
      ForEach(mates) { m in
        Button { if m.id != pr.id { store.open(m.id) } } label: {
          Circle().fill(m.dot).frame(width: z(19), height: z(19))
            .overlay(Text("\(m.order)").font(.system(size: Zoom.s * 10, weight: .bold).monospacedDigit()).foregroundStyle(.white))
            .opacity(m.id == pr.id ? 1 : 0.55)
            .padding(z(2.5))
            .overlay(Circle().strokeBorder(Color.primary.opacity(m.id == pr.id ? 0.85 : 0), lineWidth: 1.5))
        }
        .buttonStyle(.plain).help("#\(String(m.number)) \(m.title)")
      }
      Text("\(pr.order) of \(mates.count)").font(.system(size: Zoom.s * 11).monospacedDigit()).foregroundStyle(.secondary)
    }
  }
}

/// One comment or review. A review carries the color the list gave it, and the app's short verdict.
struct EventCard: View {
  let event: PRDetail.Event
  let round: Round?
  let parsed: Parsed
  let lit: Bool
  var act: ThreadAct? = nil

  private var color: Color? {
    if let round { return round.status.color }
    guard event.review else { return nil }
    return event.state == "APPROVED" ? Status.approved.color : (event.state == "CHANGES_REQUESTED" ? Status.blocked.color : nil)
  }
  private var verdict: String {
    if let round { return round.note.isEmpty ? round.status.label : round.note }
    return ["APPROVED": "Approved", "CHANGES_REQUESTED": "Asked for changes", "DISMISSED": "Dismissed"][event.state] ?? ""
  }

  var body: some View {
    Card(tint: color) {
      VStack(alignment: .leading, spacing: z(10)) {
        HStack(spacing: z(8)) {
          Byline(author: event.author, words: (event.review ? "reviewed " : "commented ") + agoWords(event.at))
          Spacer(minLength: z(4))
          if let color, !verdict.isEmpty {
            HStack(spacing: z(5)) {
              Circle().fill(color).frame(width: z(7), height: z(7))
              Text(verdict).font(.system(size: Zoom.s * 11.5, weight: .semibold)).lineLimit(1)
            }
          }
        }
        if let blocks = parsed.events[event.id], !blocks.isEmpty { MarkdownView(blocks: blocks) }
        ForEach(event.threads) { ThreadView(thread: $0, parsed: parsed, act: act) }
      }
      .padding(z(12))
    }
    .overlay(RoundedRectangle(cornerRadius: z(16), style: .continuous).strokeBorder(Color.primary.opacity(lit ? 0.7 : 0), lineWidth: 1.5).allowsHitTesting(false))
    .animation(.easeOut(duration: 0.5), value: lit)
  }
}

/// Comments on one place in the code, under the lines they are about. In the diff the lines are already there
/// above it, so it shows only the comments. A resolved one stays folded until it is clicked.
struct ThreadView: View {
  let thread: PRDetail.Thread
  let parsed: Parsed
  var act: ThreadAct? = nil
  var inDiff = false
  @StateObject private var unfolded = Box(false)

  var body: some View {
    let open = !thread.resolved || unfolded.v
    VStack(alignment: .leading, spacing: z(0)) {
      HStack(spacing: z(6)) {
        if inDiff {
          Image(systemName: "bubble.left.and.bubble.right").font(.system(size: Zoom.s * 10))
          Text(thread.notes.count == 1 ? "1 comment" : "\(thread.notes.count) comments").font(.system(size: Zoom.s * 11, weight: .medium))
          if let s = thread.start, let l = thread.line, s < l { Text("on lines \(s) to \(l)").font(.system(size: Zoom.s * 11)) }
        } else {
          Image(systemName: "doc.text").font(.system(size: Zoom.s * 10))
          Text(thread.path + (thread.line.map { ":\($0)" } ?? "")).font(.system(size: Zoom.s * 11, design: .monospaced)).lineLimit(1).truncationMode(.head)
        }
        Spacer(minLength: z(4))
        if thread.resolved {
          Label("Resolved", systemImage: "checkmark").font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(Status.approved.color)
          Image(systemName: "chevron.right").font(.system(size: Zoom.s * 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
        } else if thread.outdated { Text("Outdated").font(.system(size: Zoom.s * 10.5, weight: .semibold)) }
      }
      .foregroundStyle(.secondary).padding(.horizontal, z(10)).frame(height: z(28))
      .contentShape(Rectangle())
      .onTapGesture { if thread.resolved { withAnimation(.snappy(duration: 0.2)) { unfolded.v.toggle() } } }
      if open {
        if !inDiff {
          let lines = thread.hunk.split(separator: "\n", omittingEmptySubsequences: false).suffix(5)
          ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
            Text(String(l)).font(.system(size: Zoom.s * 11, design: .monospaced)).lineLimit(1)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, z(10)).frame(height: z(17))
              .background(l.hasPrefix("+") ? Status.approved.color.opacity(0.16) : (l.hasPrefix("-") ? Status.blocked.color.opacity(0.16) : Color.clear))
          }
        }
        VStack(alignment: .leading, spacing: z(10)) {
          ForEach(thread.notes) { n in
            VStack(alignment: .leading, spacing: z(5)) {
              Byline(author: n.author, words: agoWords(n.at))
              if n.body.contains("```suggestion") { NoteBody(text: n.body, code: lastLine) }
              else if let b = parsed.notes[n.id] { MarkdownView(blocks: b) }
            }
          }
          if let act { ThreadFoot(act: act, thread: thread) }
        }
        .padding(z(10))
      }
    }
    .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Tone.well))
    .clipShape(RoundedRectangle(cornerRadius: z(10), style: .continuous))
    .opacity(thread.resolved && !open ? 0.7 : 1)
  }

  /// The line a suggestion replaces: the last one of the piece of diff the thread hangs on.
  private var lastLine: String? {
    guard let l = thread.hunk.split(separator: "\n").last, l.first == "+" || l.first == " " else { return nil }
    return String(l.dropFirst())
  }
}

/// A comment on the whole pull request. The verdict, approve or send back, is in the review bar at the foot.
struct CommentBox: View {
  @ObservedObject var store: PRStore
  let id: Int
  @StateObject private var text = Box("")
  @StateObject private var sending = Box(false)

  var body: some View {
    Card {
      VStack(alignment: .trailing, spacing: z(8)) {
        TextEditor(text: $text.v).font(.system(size: Zoom.s * 13)).scrollContentBackground(.hidden)
          .frame(minHeight: z(54), maxHeight: z(160)).padding(z(6))
          .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Tone.well))
          .overlay(alignment: .topLeading) {
            if text.v.isEmpty { Text("Write a comment").font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).padding(.horizontal, z(11)).padding(.vertical, z(6)).allowsHitTesting(false) }
          }
        HStack(spacing: z(8)) {
          Spacer()
          send(sending.v ? "Posting" : "Comment", nil, .accentColor, needsWords: true) { await store.comment(id, $0) }
        }
      }
      .padding(z(8))
    }
  }

  private func send(_ title: String, _ icon: String?, _ color: Color, needsWords: Bool, _ run: @escaping (String) async -> Bool) -> some View {
    let words = text.v.trimmingCharacters(in: .whitespacesAndNewlines)
    let off = sending.v || (needsWords && words.isEmpty)
    return Button {
      sending.v = true
      Task { if await run(words) { text.v = "" }; sending.v = false }
    } label: {
      HStack(spacing: z(4)) {
        if let icon { Image(systemName: icon).font(.system(size: Zoom.s * 9.5, weight: .bold)) }
        Text(title).font(.system(size: Zoom.s * 11, weight: .semibold))
      }
      .padding(.horizontal, z(12)).frame(height: z(26)).foregroundStyle(.white)
      .glass(Capsule(), tint: color, plain: color.opacity(0.4)).contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(off).opacity(off ? 0.5 : 1)
  }
}

/// The code editors Perch knows how to open a file in, at a line when the editor can do that.
enum Editors {
  struct Editor { let name: String; let id: String; let scheme: String? }
  static let known = [
    Editor(name: "Cursor", id: "com.todesktop.230313mzl4w4u92", scheme: "cursor"),
    Editor(name: "VS Code", id: "com.microsoft.VSCode", scheme: "vscode"),
    Editor(name: "Windsurf", id: "com.exafunction.windsurf", scheme: "windsurf"),
    Editor(name: "Zed", id: "dev.zed.Zed", scheme: "zed"),
    Editor(name: "Sublime Text", id: "com.sublimetext.4", scheme: nil),
    Editor(name: "Xcode", id: "com.apple.dt.Xcode", scheme: nil),
  ]
  static let installed = known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
  /// The one picked last, or the first one found.
  static var current: Editor? { installed.first { $0.id == UserDefaults.standard.string(forKey: "editor") } ?? installed.first }
  static func choose(_ e: Editor) { UserDefaults.standard.set(e.id, forKey: "editor") }

  static func open(_ path: String, line: Int? = nil, in e: Editor) {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return }
    if let scheme = e.scheme, !isDir.boolValue, let p = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
       let url = URL(string: "\(scheme)://file\(p)" + (line.map { ":\($0)" } ?? "")) {
      NSWorkspace.shared.open(url)
    } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: e.id) {
      NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
  }
}

struct FileHead: View {
  let file: DiffFile
  let open: Bool
  var state = "UNVIEWED"
  var notes = 0
  var current = false
  var viewed: (() -> Void)? = nil
  var edit: (() -> Void)? = nil
  var whole: Bool? = nil             // nil: the file has no "whole" to show; true: the whole file is shown
  var showWhole: (() -> Void)? = nil
  let toggle: () -> Void

  var body: some View {
    let name = (file.path as NSString).lastPathComponent
    let dir = (file.path as NSString).deletingLastPathComponent
    let read = file.id < 0  // a file of the project read whole, not one this pull request changed
    HStack(spacing: z(8)) {
      Image(systemName: read ? "doc.text" : "chevron.right").font(.system(size: Zoom.s * (read ? 11 : 9), weight: .bold)).foregroundStyle(.secondary)
        .rotationEffect(.degrees(open && !read ? 90 : 0)).frame(width: z(14))
      // The folder quiet, the file's own name plain: the eye finds the file.
      (Text(dir.isEmpty ? "" : dir + "/").foregroundStyle(.secondary) + Text(name))
        .font(.system(size: Zoom.s * 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
      if !file.note.isEmpty { Text(file.note).font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).lineLimit(1) }
      if state == "DISMISSED" {
        Text("Changed since you viewed it").font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(Ask.back.color).lineLimit(1)
      }
      Spacer(minLength: z(6))
      if notes > 0 {
        HStack(spacing: z(3)) {
          Image(systemName: "bubble.left.fill").font(.system(size: Zoom.s * 9))
          Text("\(notes)")
        }
        .foregroundStyle(.secondary)
      }
      if !read {
        Text("+\(file.adds)").foregroundStyle(Status.approved.color)
        Text("−\(file.dels)").foregroundStyle(Status.blocked.color)
      }
      if let whole, let showWhole, open {
        Button(action: showWhole) {
          Image(systemName: whole ? "text.line.first.and.arrowtriangle.forward" : "doc.text").font(.system(size: Zoom.s * 11.5, weight: .semibold))
            .foregroundStyle(whole ? Color.accentColor : .secondary)
            .frame(width: z(24), height: z(24)).background(RoundedRectangle(cornerRadius: z(6)).fill(Color.accentColor.opacity(whole ? 0.14 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(whole ? "Show only the changes" : "Show the whole file, with the changes in place")
      }
      if let edit {
        Button(action: edit) {
          Image(systemName: "arrow.up.forward.square").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary)
            .frame(width: z(24), height: z(24)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Open this file in your editor, at the first changed line")
      }
      if let viewed { ViewedBox(state: state, toggle: viewed) }
    }
    .font(.system(size: Zoom.s * 11, weight: .semibold).monospacedDigit())
    .padding(.leading, z(10)).padding(.trailing, z(viewed == nil ? 10 : 4)).frame(height: z(36))
    .plate(RoundedRectangle(cornerRadius: z(11), style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: z(11), style: .continuous).strokeBorder(Color.accentColor.opacity(current ? 0.55 : 0), lineWidth: 1.5))
    .contentShape(Rectangle())
    .onTapGesture(perform: toggle)
    .padding(.top, z(4))
    .opacity(state == "VIEWED" && !open ? 0.7 : 1)
    // Solid, so the code that scrolls under a header stuck at the top does not show through it.
    .background(Color(nsColor: Tone.desk))
  }
}

/// One line of the diff. Pointing at it shows the + that opens a comment on it.
struct DiffRow: View {
  let line: DiffLine
  var picked = false
  var one = false  // a file read whole, not a diff: one column of line numbers
  var comment: ((Bool) -> Void)? = nil  // shift held: a range
  @StateObject private var h = Box(false)

  var body: some View {
    if line.kind == 3 {
      Text(line.text).font(.system(size: Zoom.s * 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, z(10)).frame(height: z(22))
        .background(Color.primary.opacity(0.05))
        .padding(.top, z(-8))
    } else {
      HStack(alignment: .firstTextBaseline, spacing: z(0)) {
        if !one { Text(line.old > 0 ? String(line.old) : "").frame(width: z(36), alignment: .trailing) }
        Text(line.new > 0 ? String(line.new) : "").frame(width: z(one ? 44 : 36), alignment: .trailing)
        Text(line.kind == 1 ? "+" : (line.kind == 2 ? "−" : " ")).frame(width: z(18))
          .foregroundStyle(line.kind == 1 ? Status.approved.color : Status.blocked.color)
        Text(line.rich ?? AttributedString(line.text)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.system(size: Zoom.s * 11.5, design: .monospaced)).foregroundStyle(.tertiary)
      .padding(.vertical, z(1.5)).padding(.trailing, z(8))
      .background(picked ? Color.accentColor.opacity(0.16) : line.kind == 1 ? Status.approved.color.opacity(0.15) : (line.kind == 2 ? Status.blocked.color.opacity(0.15) : Tone.well))
      // A thin strip at the edge, as editors mark changed lines in their gutter.
      .overlay(alignment: .leading) { if line.kind == 1 || line.kind == 2 { Rectangle().fill(line.kind == 1 ? Status.approved.color : Status.blocked.color).frame(width: z(3)) } }
      .overlay(alignment: .leading) { if h.v, comment != nil { PlusMark { comment?(NSEvent.modifierFlags.contains(.shift)) } } }
      .contentShape(Rectangle())
      .onHover { Hover.set(h, $0) }
      .padding(.top, z(-8))
    }
  }
}

/// The small blue + at the start of a line, under the pointer.
struct PlusMark: View {
  let run: () -> Void
  var body: some View {
    Button(action: run) {
      Image(systemName: "plus").font(.system(size: Zoom.s * 9, weight: .heavy)).foregroundStyle(.white)
        .frame(width: z(17), height: z(17)).background(RoundedRectangle(cornerRadius: z(5)).fill(Color.accentColor))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).padding(.leading, z(3))
    .help("Comment on this line. Shift-click a second line for a range.")
  }
}

/// One row of the side by side view: the old line at the left, the new one at the right.
struct SplitRow: View {
  let pair: Pair
  let picked: (String, Int) -> Bool
  let comment: (String, DiffLine, Bool) -> Void

  var body: some View {
    if let l = pair.left, l.kind == 3 {
      DiffRow(line: l)
    } else {
      HStack(spacing: 0) {
        Half(line: pair.left, side: "LEFT", picked: pair.left.map { picked("LEFT", $0.old) } ?? false, comment: comment)
        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        Half(line: pair.right, side: "RIGHT", picked: pair.right.map { picked("RIGHT", $0.new) } ?? false, comment: comment)
      }
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, z(-8))
    }
  }

  private struct Half: View {
    let line: DiffLine?
    let side: String
    let picked: Bool
    let comment: (String, DiffLine, Bool) -> Void
    @StateObject private var h = Box(false)

    var body: some View {
      let n = line.map { side == "LEFT" ? $0.old : $0.new } ?? 0
      let changed = line.map { side == "LEFT" ? $0.kind == 2 : $0.kind == 1 } ?? false
      let color = side == "LEFT" ? Status.blocked.color : Status.approved.color
      HStack(alignment: .firstTextBaseline, spacing: z(0)) {
        Text(n > 0 ? String(n) : "").frame(width: z(36), alignment: .trailing).foregroundStyle(.tertiary)
        Text(changed ? (side == "LEFT" ? "−" : "+") : " ").frame(width: z(16)).foregroundStyle(color)
        Text(line.map { $0.rich ?? AttributedString($0.text) } ?? "").fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.system(size: Zoom.s * 11.5, design: .monospaced))
      .padding(.vertical, z(1.5)).padding(.trailing, z(6))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(picked ? Color.accentColor.opacity(0.16) : line == nil ? Color.primary.opacity(0.04) : changed ? color.opacity(0.15) : Tone.well)
      .overlay(alignment: .leading) {
        if h.v, let line, n > 0 { PlusMark { comment(side, line, NSEvent.modifierFlags.contains(.shift)) } }
      }
      .contentShape(Rectangle())
      .onHover { Hover.set(h, $0) }
    }
  }
}

// MARK: - Header facts

/// One line under the title: who opened it and when, the branches, the size and the files.
struct HeadMeta: View {
  let pr: PR?
  let d: PRDetail?
  @StateObject private var copied = Box(false)

  var body: some View {
    let author = d?.author ?? pr?.author ?? ""
    let opened = d?.createdAt ?? pr?.createdAt
    let plus = d?.additions ?? pr?.plus ?? 0, minus = d?.deletions ?? pr?.minus ?? 0
    let files = d?.changedFiles ?? pr?.files ?? 0
    let head = d?.head ?? pr?.head ?? "", base = d?.base ?? pr?.base ?? ""
    HStack(spacing: z(14)) {
      if !author.isEmpty {
        HStack(spacing: z(6)) {
          Face(login: author, url: pr?.avatar ?? "", size: 18)
          Text(author).font(.system(size: Zoom.s * 12.5, weight: .semibold))
          if let opened, opened > .distantPast { Text("opened " + agoWords(opened)).foregroundStyle(.secondary) }
        }
      }
      if !head.isEmpty {
        Button {
          NSPasteboard.general.clearContents(); NSPasteboard.general.setString(head, forType: .string)
          Feel.play(.copied)
          withAnimation(.snappy(duration: 0.15)) { copied.v = true }
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation(.snappy(duration: 0.2)) { copied.v = false } }
        } label: {
          HStack(spacing: z(5)) {
            Text(base).foregroundStyle(.secondary)
            Image(systemName: "arrow.left").font(.system(size: Zoom.s * 8, weight: .bold)).foregroundStyle(.tertiary)
            Text(head).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
            Image(systemName: copied.v ? "checkmark" : "doc.on.doc").font(.system(size: Zoom.s * 9, weight: .semibold))
              .foregroundStyle(copied.v ? Status.approved.color : Color.secondary)
            if copied.v { Text("Copied").font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(Status.approved.color).transition(.opacity) }
          }
          .font(.system(size: Zoom.s * 11.5, design: .monospaced))
          .padding(.horizontal, z(8)).frame(height: z(22))
          .background(Capsule().fill(Color.primary.opacity(0.06)))
          .contentShape(Capsule())
        }
        .buttonStyle(.plain).help("Copy the branch name")
      }
      if plus + minus > 0 {
        HStack(spacing: z(6)) {
          Text("+\(plus)").foregroundStyle(Status.approved.color)
          Text("−\(minus)").foregroundStyle(Status.blocked.color)
          DiffBlocks(plus: plus, minus: minus)
        }
        .font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit())
        .help("\(plus) lines added, \(minus) removed")
      }
      if files > 0 { Text(files == 1 ? "1 file" : "\(files) files").foregroundStyle(.secondary) }
    }
    .font(.system(size: Zoom.s * 12)).lineLimit(1)
  }
}

/// GitHub's five small squares: how much of the change is added, how much removed. A small change leaves some grey.
struct DiffBlocks: View {
  let plus: Int
  let minus: Int

  var body: some View {
    let total = plus + minus
    let filled = min(5, total)
    let green = total == 0 ? 0 : min(filled, Int((Double(plus) / Double(total) * Double(filled)).rounded()))
    HStack(spacing: z(1.5)) {
      ForEach(0..<5, id: \.self) { i in
        RoundedRectangle(cornerRadius: z(1.5), style: .continuous)
          .fill(i < green ? Status.approved.color : i < filled ? Status.blocked.color : Color.primary.opacity(0.15))
          .frame(width: z(7), height: z(7))
      }
    }
  }
}

/// Where the merge stands, in three equal cells: the checks, the open comments, the approvals.
struct MergeBoard: View {
  let pr: PR
  let d: PRDetail?

  var body: some View {
    HStack(spacing: 0) {
      checks
      Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1).padding(.vertical, z(10))
      comments
      Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1).padding(.vertical, z(10))
      approvals
    }
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Color.primary.opacity(0.045)))
  }

  private var checks: some View {
    let passed = d.map { $0.checks.filter { $0.rank == 2 }.count } ?? pr.checksPassed
    let failed = d.map { $0.checks.filter { $0.rank == 0 }.count } ?? pr.checksFailed
    let running = d.map { $0.checks.filter { $0.rank == 1 }.count } ?? pr.checksRunning
    let total = passed + failed + running
    let text = total == 0 ? "No checks" : failed > 0 ? "\(failed) failed" : running > 0 ? "\(passed) of \(total) passed" : "All \(total) passed"
    return cell("Checks", text, failed > 0 ? Status.blocked.color : nil, [(Status.approved.color, passed), (Status.blocked.color, failed), (Color.primary.opacity(0.2), running)])
  }

  private var comments: some View {
    let threads = d?.events.flatMap(\.threads) ?? []
    let open = d == nil ? pr.unresolved : threads.filter { !$0.resolved }.count
    let done = d == nil ? 0 : threads.count - open
    let said = d.map { $0.events.filter { !$0.body.isEmpty }.count + threads.reduce(0) { $0 + $1.notes.count } } ?? pr.comments
    let text = open > 0 ? "\(open) unresolved" : done > 0 ? "All resolved" : said == 0 ? "None yet" : said == 1 ? "1 comment" : "\(said) comments"
    return cell("Comments", text, open > 0 ? Ask.back.color : nil, [(Status.approved.color, done), (Ask.back.color, open)])
  }

  private var approvals: some View {
    let people = (d?.reviewers).flatMap { $0.isEmpty ? nil : $0 } ?? pr.reviewers
    let yes = people.filter { $0.state == "APPROVED" }.count
    let no = people.filter { $0.state == "CHANGES_REQUESTED" }.count
    let text = people.isEmpty ? "No reviewers" : no > 0 && yes == 0 ? (no == 1 ? "1 asked for changes" : "\(no) asked for changes") : "\(yes) of \(people.count) approved"
    return cell("Approvals", text, no > 0 && yes == 0 ? Status.blocked.color : nil, [(Status.approved.color, yes), (Status.blocked.color, no), (Color.primary.opacity(0.2), people.count - yes - no)])
  }

  private func cell(_ label: String, _ text: String, _ tint: Color?, _ parts: [(Color, Int)]) -> some View {
    VStack(alignment: .leading, spacing: z(5)) {
      Text(label).font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
      Text(text).font(.system(size: Zoom.s * 13, weight: .semibold).monospacedDigit()).foregroundStyle(tint ?? Color.primary).lineLimit(1).minimumScaleFactor(0.85)
      Segments(parts: parts).padding(.top, z(2))
    }
    .padding(.horizontal, z(14)).padding(.vertical, z(11))
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A thin bar cut in one piece per thing counted, each in its color. Many things share the pieces fairly.
struct Segments: View {
  let parts: [(Color, Int)]

  var body: some View {
    let total = parts.reduce(0) { $0 + $1.1 }
    let n = min(total, 14)
    // Each color gets its share of the pieces, and at least one when it has anything.
    var colors: [Color] = []
    if n > 0 {
      for (c, k) in parts where k > 0 { colors += Array(repeating: c, count: max(1, Int((Double(k) / Double(total) * Double(n)).rounded()))) }
    }
    return HStack(spacing: z(2)) {
      if colors.isEmpty { Capsule().fill(Color.primary.opacity(0.1)) }
      ForEach(Array(colors.enumerated()), id: \.offset) { _, c in Capsule().fill(c) }
    }
    .frame(height: z(4))
  }
}

/// Beside the merge board: who reviews it and what each said, then its labels.
struct SideFacts: View {
  let pr: PR
  let d: PRDetail?

  var body: some View {
    let people = (d?.reviewers).flatMap { $0.isEmpty ? nil : $0 } ?? pr.reviewers
    VStack(alignment: .leading, spacing: z(14)) {
      if !people.isEmpty {
        VStack(alignment: .leading, spacing: z(7)) {
          Text("Reviewers").font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
          ForEach(people) { r in
            HStack(spacing: z(7)) {
              Face(login: r.login, url: r.avatar, size: 18)
              Text(r.login).font(.system(size: Zoom.s * 12.5, weight: .medium)).lineLimit(1)
              Spacer(minLength: z(6))
              mark(r.state)
            }
            .help(r.login + ": " + (["APPROVED": "approved", "CHANGES_REQUESTED": "asked for changes", "REQUESTED": "asked to review, not yet", "COMMENTED": "commented", "DISMISSED": "dismissed"][r.state] ?? r.state.lowercased()))
          }
        }
      }
      if !pr.labels.isEmpty {
        VStack(alignment: .leading, spacing: z(7)) {
          Text("Labels").font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
          HStack(spacing: z(5)) {
            ForEach(pr.labels, id: \.self) { l in
              let c = tagColor(l.color)
              Text(l.name).font(.system(size: Zoom.s * 11, weight: .semibold)).lineLimit(1)
                .foregroundStyle(c).padding(.horizontal, z(8)).frame(height: z(20))
                .background(Capsule().fill(c.opacity(0.16)))
                .overlay(Capsule().strokeBorder(c.opacity(0.3), lineWidth: 1))
            }
          }
        }
      }
    }
  }

  @ViewBuilder private func mark(_ state: String) -> some View {
    switch state {
    case "APPROVED": Image(systemName: "checkmark").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(Status.approved.color)
    case "CHANGES_REQUESTED": Image(systemName: "arrow.uturn.backward").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(Status.blocked.color)
    case "REQUESTED": Circle().fill(Status.waiting.color).frame(width: z(7), height: z(7))
    default: Image(systemName: "bubble.left").font(.system(size: Zoom.s * 10, weight: .semibold)).foregroundStyle(.secondary)
    }
  }
}

/// A label's GitHub color, from its six hex digits, lifted a little so a dark one still reads on the dark sheet.
func tagColor(_ hex: String) -> Color {
  let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
  let c = NSColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
  return Color(nsColor: c.blended(withFraction: 0.25, of: .white) ?? c)
}
