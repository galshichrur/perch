// One pull request, inside the window: what GitHub's page shows, in the app's own glass and colors.
import AppKit
import SwiftUI

/// Compact UTF-16 syntax token span (16 bytes, zero heap refcount) replacing SwiftUI `AttributedString`.
struct CodeSpan: Sendable {
  let start: Int
  let len: Int
  let kind: UInt8
}

/// Optional word-level diff highlight range (UTF-16 offsets) on a changed line.
struct WordMark: Sendable {
  let start: Int
  let len: Int
  let added: Bool
}

struct DiffLine: Identifiable {
  let id: Int
  let kind: UInt8  // 0 unchanged, 1 added, 2 removed, 3 the "@@" line, 4 the fold between two changes
  let old: Int
  let new: Int
  let text: String
  var spans: [CodeSpan] = []   // syntax color spans (UTF-16 ranges)
  var mark: WordMark? = nil    // word-level diff highlight (UTF-16 range)
  var fold: Gap? = nil         // kind 4: which gap it is and how much of it is hidden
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
        let spans = files[i].lines.count < 3000 ? (lang.map { Syntax.paint(text, $0) } ?? []) : []
        if line.hasPrefix("+") { files[i].adds += 1; files[i].lines.append(DiffLine(id: n, kind: 1, old: 0, new: new, text: text, spans: spans)); new += 1 }
        else if line.hasPrefix("-") { files[i].dels += 1; files[i].lines.append(DiffLine(id: n, kind: 2, old: old, new: 0, text: text, spans: spans)); old += 1 }
        else { files[i].lines.append(DiffLine(id: n, kind: 0, old: old, new: new, text: text, spans: spans)); old += 1; new += 1 }
      }
    }
    for i in files.indices where files[i].lines.count < 3000 { Words.mark(&files[i].lines) }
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
      let target = store.target(opened.id)
      if !target.isEmpty, let app = target.best(OpenPrefs.shared) {
        RowOpenButton(target: target, app: app, size: 26, glass: true).equatable().keyHint("⌘O")
      }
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

/// Consolidated per-PR UI state for `DetailView` (1 `@StateObject` instead of 13 separate `Box` observers).
@MainActor
private final class DetailUI: ObservableObject {
  var tab: DetailTab
  var flipped: Set<String> = []
  var lit: String? = nil
  var checkout: (root: String, exact: Bool)? = nil
  var built: Int = 0
  var whole: Bool = false
  var width: CGFloat = 680
  var shown: [String: [Int: Shown]] = [:]
  var browse: String? = nil
  var looked: Bool = false
  var keys: Any? = nil
  var change: Int = -1
  var spot: Int = -1
  let findFile = Box(0)
  let hiddenRunsBox = Box(Set<UUID>())

  init(tab: DetailTab) { self.tab = tab }
  func bump() { objectWillChange.send() }
}

struct DetailView: View {
  @ObservedObject var store: PRStore
  @ObservedObject var pages: Pages
  @ObservedObject var rv = Reviewing.shared
  @ObservedObject private var guides = GuideStore.shared
  let opened: Opened
  @StateObject private var ui: DetailUI
  private let home = WindowRef()

  init(store: PRStore, opened: Opened) {
    self.store = store
    self.pages = store.pages
    self.opened = opened
    _ui = StateObject(wrappedValue: DetailUI(tab: opened.tab))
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
  private var local: String { ui.checkout?.root ?? "" }
  private var treeKey: String { ProjectTree.key(repo, sha) }
  /// Reads the project's list of files, once the copy on this Mac was looked for, so git answers when it can.
  private func startProject() { if ui.looked, ui.tab == .files, !sha.isEmpty { ProjectTree.shared.load(repo, sha, local: local) } }

  /// The list of files stands at the side when the page is wide enough for it and the code.
  private var rail: Bool { ui.tab == .files && ui.width >= z(900) && store.details[id] != nil }
  private var canSplit: Bool { ui.width - (rail ? z(270) : 0) >= z(760) }

  var body: some View {
    let d = store.details[opened.id]
    let p = store.parsed[opened.id]
    let isFiles = ui.tab == .files && d != nil
    ScrollViewReader { proxy in
      HStack(spacing: 0) {
        if rail {
          let files = shown(d, p)
          ProjectRail(rv: rv, store: store, id: id, key: treeKey, files: files, d: d, notes: notes(d, p),
                      browse: ui.browse, focus: ui.findFile) { open($0, files, proxy) }
            .frame(width: z(270))
          Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1)
        }
        ScrollView(showsIndicators: true) {
          Group {
            if isFiles {
              LazyVStack(alignment: .leading, spacing: z(8), pinnedViews: [.sectionHeaders]) { page(opened, d, p, proxy) }
            } else {
              VStack(alignment: .leading, spacing: z(8)) { page(opened, d, p, proxy) }
            }
          }
          // The code takes all the room there is. Everything else keeps a width that reads well, in the middle.
          .frame(maxWidth: isFiles ? .infinity : z(860)).frame(maxWidth: .infinity)
          .padding(.horizontal, z(isFiles ? 10 : 22)).padding(.bottom, z(d?.state == "OPEN" ? 56 : 10))
          .background(QuietScroller())
        }
        .overlay(alignment: .bottomTrailing) {
          VStack(alignment: .trailing, spacing: z(8)) {
            DetailAgentBanner(id: id, hiddenRuns: ui.hiddenRunsBox)
            if let d, d.state == "OPEN" {
              ReviewBar(rv: rv, store: store, id: id, d: d, mine: mine)
            }
          }
          .padding(.horizontal, z(14)).padding(.bottom, z(12))
        }
      }
      .background(GeometryReader { g in
        Color.clear
          .onAppear { if g.size.width > 10, abs(ui.width - g.size.width) > 1 { ui.width = g.size.width; ui.bump() } }
          .onChange(of: g.size.width) { _, w in if w > 10, abs(ui.width - w) > 1 { ui.width = w; ui.bump() } }
      })
      .background(WindowReader(ref: home))
      .environment(\.pictureSet, p.map { p in
        let all = p.pictureURLs
        guard let vids = self.pr?.videos, !vids.isEmpty else { return all }
        let films = Set(vids)
        return all.filter(films.contains) + all.filter { !films.contains($0) }
      } ?? [])
      // A link to another pull request of this repository opens here, not in the browser.
      .environment(\.openURL, OpenURLAction { url in store.follow(url); return .handled })
      // A page read after it opened, or read again with new comments: build what is not there yet.
      .onChange(of: pages.details[opened.id]?.fetched) { buildRest(); rv.loadSince(store, id); startProject() }
      .onChange(of: ui.tab) { startProject() }
      .onAppear {
        listen(proxy)
        activate(opened, proxy: proxy)
      }
      .onDisappear { if let k = ui.keys { NSEvent.removeMonitor(k); ui.keys = nil } }
    }
  }

  /// Runs deferred post-first-frame setup once the first frame is painted.
  private func activate(_ o: Opened, proxy: ScrollViewProxy) {
    let head = pages.details[o.id]?.head ?? store.find(o.id)?.head ?? ""
    let repo = Repos.repo(of: o.id)
    if demo {
      ui.checkout = ("/demo/" + (head.isEmpty ? "main" : head), true)
      ui.looked = true
      startProject()
    } else {
      let fallbackCwd = Writers.shared.byPR[o.id]?.cwd
      Task.detached(priority: .utility) {
        let main = Config.localRepo(repo)
        let on = main.isEmpty ? nil : ([main] + Scan.worktrees(of: main)).first { Scan.branch(of: $0) == head }
        let resolved: (String, Bool)?
        if !main.isEmpty {
          resolved = (on ?? main, on != nil)
        } else if let cwd = fallbackCwd, FileManager.default.fileExists(atPath: cwd) {
          resolved = (cwd, Scan.branch(of: cwd) == head)
        } else {
          resolved = nil
        }
        await MainActor.run {
          if let resolved { ui.checkout = resolved }
          ui.looked = true
          ui.bump()
          startProject()
        }
      }
    }
    // The first frame shows what fits on screen. The rest of a long description or diff follows right after.
    DispatchQueue.main.async {
      ui.whole = true
      ui.bump()
    }
    // Pictures: `--browse <path>` opens a file of the project, `--whole <path>` shows a changed file whole.
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--browse"), args.count > i + 1 { ui.browse = args[i + 1]; ui.bump() }
    if let i = args.firstIndex(of: "--whole"), args.count > i + 1 { ui.shown[args[i + 1]] = [-1: .all]; ui.bump() }
    buildRest()
    rv.loadSince(store, o.id)
    guard let key = o.focus else { return }
    ui.lit = key; ui.bump()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { proxy.scrollTo(key, anchor: .top) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { ui.lit = nil; ui.bump() }
  }

  // MARK: Keys

  /// The keys a reviewer keeps pressing, as on GitHub: j and k between files, v for viewed, and a few more.
  private func listen(_ proxy: ScrollViewProxy) {
    guard ui.keys == nil else { return }
    ui.keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      MainActor.assumeIsolated { key(e, proxy) } ? nil : e
    }
  }

  private func key(_ e: NSEvent, _ proxy: ScrollViewProxy) -> Bool {
    guard let w = home.window, e.window === w, w.isKeyWindow else { return false }
    // Command P finds a file of the project, as in every editor.
    // Only where the list of files can stand: on a narrow page there is nothing to type in, so the key is left alone.
    if e.modifierFlags.intersection([.command, .option, .control]) == .command, e.charactersIgnoringModifiers == "p", store.details[id] != nil, ui.width >= z(900) {
      ui.tab = .files; ui.bump(); ui.findFile.v += 1; return true
    }
    guard !typing(w) else { return false }
    if e.keyCode == 53, ui.browse != nil { ui.browse = nil; ui.bump(); return true }  // Escape: back to all the changes
    guard e.modifierFlags.intersection([.command, .option, .control]).isEmpty, let ch = e.charactersIgnoringModifiers else { return false }
    let d = store.details[id], p = store.parsed[id]
    let files = shown(d, p)
    let cur = DiffCursor.shared.index[id] ?? -1
    switch ch {
    case "f": ui.tab = .files; ui.bump()
    case "c": ui.tab = .talk; ui.bump()
    case "r": if d?.state == "OPEN" { withAnimation(.snappy(duration: 0.22)) { rv.finishing = rv.finishing == id ? nil : id } }
    case "j" where ui.tab == .files: go(min(files.count - 1, cur + 1), files, proxy)
    case "k" where ui.tab == .files: go(max(0, cur - 1), files, proxy)
    case "v" where ui.tab == .files:
      let i = max(0, cur)
      guard files.indices.contains(i) else { return false }
      let was = rv.state(id, files[i].path, d) == "VIEWED"
      rv.toggleViewed(store, id, files[i].path)
      if !was { go(min(files.count - 1, i + 1), files, proxy) }
    case "x" where ui.tab == .files:
      guard files.indices.contains(cur) else { return false }
      ui.flipped.formSymmetricDifference([files[cur].path]); ui.bump()
    case "s" where ui.tab == .files && rv.canSince(d): rv.since[id] = !rv.showsSince(id, pr, d)
    case "u" where ui.tab == .files && canSplit: rv.split.toggle()
    case "g":
      guard let g = guides.guide(id, sha), !g.read.isEmpty else { return false }
      let seen = guides.seen(id, sha)
      ui.spot = g.read.firstIndex { !seen.contains($0.id) } ?? (ui.spot + 1) % g.read.count
      goSpot(g.read[ui.spot], proxy)
    case "n" where ui.tab == .files: step(1, files, proxy)
    case "p" where ui.tab == .files: step(-1, files, proxy)
    case "t" where rail: ui.findFile.v += 1
    default: return false
    }
    return true
  }

  private func go(_ i: Int, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    guard files.indices.contains(i) else { return }
    if ui.tab != .files { ui.tab = .files; ui.bump() }
    DiffCursor.shared.index[id] = i
    withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("file:" + files[i].path, anchor: .top) }
  }

  /// A file picked in the tree: a changed one scrolls into view among the changes, any other opens on its own to read.
  private func open(_ path: String, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    if let i = files.firstIndex(where: { $0.path == path }) {
      let back = ui.browse != nil
      ui.browse = nil; ui.bump()
      if back { DispatchQueue.main.async { go(i, files, proxy) } } else { go(i, files, proxy) }
    } else {
      ui.browse = path; ui.bump()
      Task { _ = await ProjectTree.shared.text(repo, sha, path, local: local) }
      DispatchQueue.main.async { proxy.scrollTo("browse", anchor: .top) }
    }
  }

  /// A place of the review guide: its file opens among the changes and the page moves to its first changed line.
  private func goSpot(_ s: Guide.Spot, _ proxy: ScrollViewProxy) {
    if let i = guides.guide(id, sha)?.read.firstIndex(of: s) { ui.spot = i }
    guides.saw(id, sha, s)
    if ui.browse != nil { ui.browse = nil }
    if rv.showsSince(id, pr, store.details[id]) { rv.since[id] = false }
    let late = ui.tab != .files
    ui.tab = .files; ui.bump()
    let files = store.parsed[id]?.files ?? []
    guard let i = files.firstIndex(where: { $0.path == s.path }) else { return }
    let f = files[i]
    DiffCursor.shared.index[id] = i
    if !isOpen(f, store.details[id]) { ui.flipped.formSymmetricDifference([f.path]); ui.bump() }
    let dr = DrawnCache.shared.get(id, drawnFrom, f, ProjectTree.shared.cached(repo, sha, f.path), ui.shown[f.path] ?? [:], prebuilt: store.parsed[id]?.initialDrawn[f.path])
    let starts = dr.lines.filter { dr.starts.contains($0.id) }
    let at = starts.last { l in
      let n = l.new > 0 ? l.new : (dr.lines.first { $0.id > l.id && $0.new > 0 }?.new ?? 0)
      return n <= s.lo + 1
    } ?? starts.first
    let key = at.map { "chg:\(f.path):\($0.id)" } ?? "file:" + f.path
    ui.lit = key
    // Coming from another tab, the changes are laid out first.
    DispatchQueue.main.asyncAfter(deadline: .now() + (late ? 0.25 : 0.02)) {
      withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(at == nil ? key : "file:" + f.path, anchor: .top) }
      if at != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(key, anchor: UnitPoint(x: 0.5, y: 0.3)) } } }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if ui.lit == key { ui.lit = nil; ui.bump() } }
  }

  /// A file named in the review guide.
  private func goFile(_ path: String, _ proxy: ScrollViewProxy) {
    let files = store.parsed[id]?.files ?? []
    guard let i = files.firstIndex(where: { $0.path == path }) else { return }
    if rv.showsSince(id, pr, store.details[id]) { rv.since[id] = false }
    let late = ui.tab != .files
    if !isOpen(files[i], store.details[id]) { ui.flipped.formSymmetricDifference([path]) }
    ui.tab = .files; ui.bump()
    DispatchQueue.main.asyncAfter(deadline: .now() + (late ? 0.25 : 0.02)) { go(i, files, proxy) }
  }

  /// Asks for the guide of the commit on screen.
  private func askGuide(_ d: PRDetail, _ p: Parsed) {
    guides.want(id: id, sha: sha, title: pr?.title ?? "", body: d.body, files: p.files)
  }

  /// The next or the previous change, across every file, round to the first after the last. A folded file opens.
  private func step(_ by: Int, _ files: [DiffFile], _ proxy: ScrollViewProxy) {
    if ui.browse != nil { ui.browse = nil; ui.bump() }
    var all: [(file: Int, key: String)] = []
    for (i, f) in files.enumerated() {
      let dr = DrawnCache.shared.get(id, drawnFrom, f, ProjectTree.shared.cached(repo, sha, f.path), ui.shown[f.path] ?? [:], prebuilt: store.parsed[id]?.initialDrawn[f.path])
      for l in dr.lines where dr.starts.contains(l.id) { all.append((i, "chg:\(f.path):\(l.id)")) }
    }
    guard !all.isEmpty else { return }
    let next = ui.change < 0 ? (by > 0 ? 0 : all.count - 1) : (ui.change + by + all.count) % all.count
    ui.change = next
    let t = all[next]
    DiffCursor.shared.index[id] = t.file
    if !isOpen(files[t.file], store.details[id]) { ui.flipped.formSymmetricDifference([files[t.file].path]); ui.bump() }
    DispatchQueue.main.async { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(t.key, anchor: .center) } }
  }

  /// Shows more of a gap between two changes, reading the file first when it is not read yet.
  private func reveal(_ f: DiffFile, _ g: Gap, up: Bool?, all: Bool) {
    let path = f.path
    func apply() {
      var m = ui.shown[path] ?? [:]
      var s = m[g.gap] ?? Shown()
      if all || up == nil { s = Shown.all } else if up == true { s.bottom += Shown.step } else { s.top += Shown.step }
      m[g.gap] = s
      withAnimation(.snappy(duration: 0.2)) { ui.shown[path] = m; ui.bump() }
    }
    if ProjectTree.shared.cached(repo, sha, path) != nil { apply(); return }
    Task { if await ProjectTree.shared.text(repo, sha, path, local: local) != nil { apply() } else { store.flash("This file could not be read") } }
  }

  /// The whole file with its changes in place, or back to only the changes.
  private func wholeFile(_ f: DiffFile) {
    if ui.shown[f.path]?[-1] != nil { withAnimation(.snappy(duration: 0.2)) { ui.shown[f.path] = nil; ui.bump() }; return }
    Task {
      guard await ProjectTree.shared.text(repo, sha, f.path, local: local) != nil else { store.flash("This file could not be read"); return }
      withAnimation(.snappy(duration: 0.2)) { ui.shown[f.path] = [-1: .all]; ui.bump() }
    }
  }

  /// Adds the remaining comments and reviews, three per frame, until all are there. A review to land on is built at once.
  private func buildRest() {
    guard let d = pages.details[opened.id] else { return }
    if let key = opened.focus, let i = d.events.firstIndex(where: { $0.key == key }) { ui.built = max(ui.built, i + 1); ui.bump() }
    func more() {
      guard ui.built < d.events.count else { return }
      DispatchQueue.main.async {
        ui.built = min(d.events.count, ui.built + 3); ui.bump(); more()
      }
    }
    more()
  }

  @ViewBuilder private func page(_ opened: Opened, _ d: PRDetail?, _ p: Parsed?, _ proxy: ScrollViewProxy) -> some View {
    // On the code the page is the code: the title shrinks to one line, and the big step waits on the other tabs.
    if ui.tab == .files, d != nil {
      Text(pr?.title ?? d.map { store.clean($0.title) } ?? "").font(.system(size: Zoom.s * 17, weight: .bold, design: .rounded)).lineLimit(1)
        .padding(.horizontal, z(6)).padding(.top, z(4)).padding(.bottom, z(4))
    } else {
      DetailHead(store: store, id: opened.id, pr: pr, d: d, p: p, tint: tint, wide: ui.width >= z(680), fullMedia: ui.whole,
                 guide: ui.tab == .files ? nil : guides.guide(id, sha), guideThinking: guides.isThinking(id, sha), mine: mine,
                 guideSeen: guides.seen(id, sha), openSpot: { goSpot($0, proxy) }, openFile: { goFile($0, proxy) })
      if let d, let p { GuideAsk(key: GuideStore.key(id, sha)) { askGuide(d, p) } }
    }
    if let d, let p {
      tabs(d, p)
      switch ui.tab {
      case .talk: talk(opened, d, p)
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

  private func tabs(_ d: PRDetail, _ p: Parsed) -> some View {
    let failed = p.failedChecks
    return HStack(spacing: z(6)) {
      ForEach(DetailTab.allCases, id: \.self) { t in
        let count = t == .talk ? d.events.count : (t == .commits ? d.commitCount : (t == .checks ? d.checks.count : (store.parsed[id]?.files.count).map { max($0, d.changedFiles) } ?? d.changedFiles))
        Button { ui.tab = t; ui.bump() } label: {
          HStack(spacing: z(5)) {
            Text(t.rawValue).font(.system(size: Zoom.s * 12, weight: .semibold))
            if count > 0 { Text("\(count)").font(.system(size: Zoom.s * 11, weight: .medium).monospacedDigit()).opacity(0.6) }
            if t == .checks, failed > 0 { Circle().fill(Status.blocked.color).frame(width: z(6), height: z(6)) }
          }
          .padding(.horizontal, z(12)).frame(height: z(28))
          .foregroundStyle(ui.tab == t ? Color.primary : Color.secondary)
          .background(Capsule().fill(ui.tab == t ? tint.opacity(0.32) : Color.clear))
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

  @ViewBuilder private func talk(_ opened: Opened, _ d: PRDetail, _ p: Parsed) -> some View {
    Card {
      VStack(alignment: .leading, spacing: z(10)) {
        Byline(author: d.author, words: "opened this " + agoWords(d.createdAt))
        if p.body.isEmpty { Text("No description").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary) }
        else { MarkdownView(blocks: ui.whole ? p.body : Array(p.body.prefix(2))) }
      }
      .padding(z(12))
    }
    // The first cards come with the first frame, the rest a few at a time on the frames after, so the page opens
    // at once and is still built whole: no guessed heights, no empty space at the end.
    ForEach(d.events.prefix(ui.built)) { e in
      EventCard(event: e, round: pr?.rounds.first { $0.key == e.key }, parsed: p, lit: ui.lit == e.key, act: d.state == "OPEN" ? ThreadAct(store: store, id: id) : nil).id(e.key)
    }
    if ui.built >= d.events.count, d.state == "OPEN" { CommentBox(store: store, id: opened.id) }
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
  private func notes(_ d: PRDetail?, _ p: Parsed?) -> [String: Int] {
    var n = p?.threadCountsByFile ?? [:]
    for x in rv.drafts[id] ?? [] { n[x.path, default: 0] += 1 }
    return n
  }

  @ViewBuilder private func files(_ d: PRDetail, _ p: Parsed, _ proxy: ScrollViewProxy) -> some View {
    if let path = ui.browse {
      DetailBrowseFile(repo: repo, sha: sha, path: path, checkout: ui.checkout, back: { ui.browse = nil; ui.bump() })
    } else {
      changes(d, p, proxy)
    }
  }

  @ViewBuilder private func changes(_ d: PRDetail, _ p: Parsed, _ proxy: ScrollViewProxy) -> some View {
    let list = shown(d, p)
    let since = rv.showsSince(id, pr, d)
    let split = rv.split && canSplit
    let done = rv.viewedCount(id, p.files, d)
    GuideAsk(key: GuideStore.key(id, sha)) { askGuide(d, p) }
    if !since, let g = guides.guide(id, sha) {
      GuideCard(guide: g, thinking: guides.isThinking(id, sha), mine: mine, seen: guides.seen(id, sha), tint: tint, open: { goSpot($0, proxy) }, openFile: { goFile($0, proxy) })
        .padding(.horizontal, z(2)).padding(.bottom, z(4))
    }
    HStack(spacing: z(8)) {
      Text("\(p.files.count) \(p.files.count == 1 ? "file" : "files")")
        .font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit())
      Text("+\(d.additions)").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(Status.approved.color)
      Text("−\(d.deletions)").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(Status.blocked.color)
      if done > 0 {
        Text("· \(done) viewed").font(.system(size: Zoom.s * 11.5, weight: .medium).monospacedDigit()).foregroundStyle(.tertiary)
      }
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
          ui.flipped.formSymmetricDifference(want); ui.bump()
        }
      }
      if let home = ui.checkout {
        EditorOpenButton(path: home.root, exact: home.exact)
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
    let drafts = rv.drafts[id] ?? []
    let draftsByFile = drafts.isEmpty ? [:] : Dictionary(grouping: drafts, by: \.path)
    let box = rv.spot[id]
    // First frame mounts the first file (already taller than the viewport) so LazyVStack(pinnedViews:)
    // doesn't eagerly instantiate all 32 section headers synchronously on frame 0.
    let visibleList = ui.whole ? list : Array(list.prefix(1))
    ForEach(Array(visibleList.enumerated()), id: \.element.id) { i, f in
      let state = rv.state(id, f.path, d)
      let fileThreads = p.threadsByFile[f.path] ?? []
      let fileDrafts = draftsByFile[f.path] ?? []
      let fileBox = box?.path == f.path ? box : nil
      Section {
        if isOpen(f, d) { code(f, i, p, split: split, threads: fileThreads, drafts: fileDrafts, box: fileBox) }
      } header: {
        head(f, i, d, state: state, notes: (p.threadCountsByFile[f.path] ?? 0) + fileDrafts.count)
      }
    }
    if since, let s = rv.sinceFiles[id], !s.loading, s.note == nil, s.files.isEmpty {
      Card { Text("Nothing changed in the files since your review").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).padding(.vertical, z(14)) }
    }
  }

  /// A file's header: it stays at the top while its lines scroll under it.
  private func head(_ f: DiffFile, _ i: Int, _ d: PRDetail, state: String, notes: Int) -> some View {
    let fileTarget: (path: String, line: Int?)? = ui.checkout.flatMap { home in
      guard f.note != "Deleted", !Editors.installed.isEmpty else { return nil }
      let line = f.lines.first { $0.kind == 1 }?.new ?? f.lines.first { $0.new > 0 }?.new
      return (home.root + "/" + f.path, line)
    }
    let partial = !["Deleted", "Binary file", "New file"].contains(f.note)
    return FileHead(file: f, open: isOpen(f, d), state: state, notes: notes, prID: id, fileIndex: i,
                    viewed: { rv.toggleViewed(store, id, f.path); if state != "VIEWED" { ui.flipped.remove(f.path); ui.bump() } },
                    editTarget: fileTarget, whole: partial ? ui.shown[f.path]?[-1] != nil : nil, showWhole: { wholeFile(f) }) {
      DiffCursor.shared.index[id] = i; ui.flipped.formSymmetricDifference([f.path]); ui.bump()
    }
    .id("file:" + f.path)
  }

  @ViewBuilder private func code(_ f: DiffFile, _ i: Int, _ p: Parsed, split: Bool, threads: [PRDetail.Thread], drafts: [Draft], box: Spot?) -> some View {
    let dr = DrawnCache.shared.get(id, drawnFrom, f, ProjectTree.shared.cached(repo, sha, f.path), ui.shown[f.path] ?? [:], prebuilt: p.initialDrawn[f.path])
    ForEach(dr.blocks(split: split)) { b in
      switch b.kind {
      case .fold(let l): FoldRow(line: l) { up, all in reveal(f, l.fold!, up: up, all: all) }
      case .code(let c): run(c, b.id, f, i, p, threads: threads, drafts: drafts, box: box)
      }
    }
  }

  /// A piece of a run of code, up to and including a line with comments under it.
  private struct Piece: Identifiable {
    let lo: Int, hi: Int
    let note: (side: String, line: DiffLine)?
    var id: Int { lo }
  }

  /// One run of code, cut after each line that has comments or a comment box under it, with those under it.
  @ViewBuilder private func run(_ c: CodeChunk, _ key: String, _ f: DiffFile, _ i: Int, _ p: Parsed, threads: [PRDetail.Thread], drafts: [Draft], box: Spot?) -> some View {
    ForEach(pieces(c, threads, drafts, box)) { piece in
      CodeBlock(chunk: c, range: piece.lo..<piece.hi, picked: picked(c, piece.lo..<piece.hi, box)) { r, side, shift in
        guard let line = c.split ? (side == "LEFT" ? c.pairs[r].left : c.pairs[r].right) : c.lines[r] else { return }
        DiffCursor.shared.index[id] = i
        rv.pick(id, f, line, side: side, shift: shift)
      }
      .padding(.top, z(-8))
      .id(piece.lo == 0 ? key : "\(key)+\(piece.lo)")
      if let n = piece.note {
        LineNotes(rv: rv, store: store, id: id, file: f, threads: on(threads, n.side, n.line), drafts: on(drafts, n.side, n.line), box: at(box, n.side, n.line), parsed: p)
      }
    }
  }

  private func pieces(_ c: CodeChunk, _ ts: [PRDetail.Thread], _ xs: [Draft], _ box: Spot?) -> [Piece] {
    guard !ts.isEmpty || !xs.isEmpty || box != nil else { return [Piece(lo: 0, hi: c.count, note: nil)] }
    var out: [Piece] = [], lo = 0
    for r in 0..<c.count {
      let note: (side: String, line: DiffLine)?
      if c.split { note = mark(c.pairs[r], ts, xs, box) } else {
        let l = c.lines[r], side = l.kind == 2 ? "LEFT" : "RIGHT"
        note = l.kind < 3 && has(ts, xs, box, side: side, line: l) ? (side, l) : nil
      }
      if let note { out.append(Piece(lo: lo, hi: r + 1, note: note)); lo = r + 1 }
    }
    if lo < c.count { out.append(Piece(lo: lo, hi: c.count, note: nil)) }
    return out
  }

  /// The rows of a piece inside the lines picked for a comment: row × 2, and + 1 for a right half.
  private func picked(_ c: CodeChunk, _ r: Range<Int>, _ box: Spot?) -> Set<Int> {
    guard box != nil else { return [] }
    var out: Set<Int> = []
    for k in r {
      if c.split {
        if let l = c.pairs[k].left, l.kind < 3, pickedLine(box, "LEFT", l.old) { out.insert(k * 2) }
        if let l = c.pairs[k].right, l.kind < 3, pickedLine(box, "RIGHT", l.new) { out.insert(k * 2 + 1) }
      } else {
        let l = c.lines[k], side = l.kind == 2 ? "LEFT" : "RIGHT"
        if l.kind < 3, pickedLine(box, side, lineNo(side, l)) { out.insert(k * 2) }
      }
    }
    return out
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
    let shut = f.folded || guides.skips(id, sha, f.path) || rv.state(id, f.path, d) == "VIEWED"
    return shut == ui.flipped.contains(f.path)
  }
}

/// Isolated agent banner so `AgentRuns` updates never re-render `DetailView`.
private struct DetailAgentBanner: View {
  @ObservedObject private var runs = AgentRuns.shared
  let id: Int
  @ObservedObject var hiddenRuns: Box<Set<UUID>>

  var body: some View {
    if let run = runs.run(for: id), !hiddenRuns.v.contains(run.id) {
      AgentCard(run: run) { hiddenRuns.v.insert(run.id) }
    }
  }
}

/// Isolated whole-file browser so `ProjectTree` updates only re-render while browsing an unchanged file.
private struct DetailBrowseFile: View {
  @ObservedObject private var project = ProjectTree.shared
  let repo: String
  let sha: String
  let path: String
  let checkout: (root: String, exact: Bool)?
  let back: () -> Void

  var body: some View {
    let text = project.cached(repo, sha, path)
    HStack(spacing: z(8)) {
      Button(action: back) {
        Label("All changes", systemImage: "chevron.left").font(.system(size: Zoom.s * 11.5, weight: .semibold))
          .padding(.horizontal, z(10)).frame(height: z(24)).glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
      }
      .buttonStyle(.plain).help("Back to the changes (Escape)")
      Spacer()
    }
    .padding(.horizontal, z(6)).id("browse")
    let f = DiffFile(id: -1, path: path, note: "Not changed in this pull request")
    let chunks = text.map { text in
      DrawnCache.shared.whole("\(sha)|\(path)|\(text.count)") {
        let lang = text.count < 20000 ? Syntax.lang(path) : nil
        return text.enumerated().map { i, t in DiffLine(id: i + 1, kind: 0, old: i + 1, new: i + 1, text: t, spans: lang.map { Syntax.paint(t, $0) } ?? []) }
      }
    } ?? []
    Section {
      if text == nil {
        HStack(spacing: z(8)) { ProgressView().controlSize(.small).scaleEffect(0.7); Text("Reading the file").foregroundStyle(.secondary) }
          .font(.system(size: Zoom.s * 12)).frame(maxWidth: .infinity).padding(.vertical, z(30))
      } else if text?.isEmpty == true {
        Text("This file is empty").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, z(30))
      } else {
        ForEach(Array(chunks.enumerated()), id: \.offset) { _, c in CodeBlock(chunk: c, range: 0..<c.count).padding(.top, z(-8)) }
      }
    } header: {
      FileHead(file: f, open: true, editTarget: checkout.flatMap { home in Editors.installed.isEmpty ? nil : (home.root + "/" + path, nil) }) {}
    }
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
  var p: Parsed? = nil
  let tint: Color
  var wide: Bool = true
  var fullMedia: Bool = true
  /// The review guide in short, on every tab but Files, where it stands whole.
  var guide: Guide? = nil
  var guideThinking = false
  var mine = false
  var guideSeen: Set<String> = []
  var openSpot: (Guide.Spot) -> Void = { _ in }
  var openFile: (String) -> Void = { _ in }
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
      // Its pictures first: for most pull requests they say more than any line of text.
      if let media = pr?.media, !media.isEmpty { PictureStrip(urls: fullMedia ? media : Array(media.prefix(6))) }
      // One line: where it stands. The color is the state's own.
      HStack(spacing: z(8)) {
        Circle().fill(pr?.conflicting == true || pr?.ciFailed == true ? Status.blocked.color : state.color).frame(width: z(9), height: z(9))
        Text(words).font(.system(size: Zoom.s * 14, weight: .medium)).foregroundStyle(.secondary).lineLimit(2)
        Spacer(minLength: z(10))
        if let pr, live { ReviewerFaces(people: (d?.reviewers).flatMap { $0.isEmpty ? nil : $0 } ?? pr.reviewers) }
      }
      if let pr, live {
        HStack(spacing: z(10)) {
          next(pr)
          Spacer(minLength: 0)
        }
        .padding(.top, z(2))
        if pr.kind == .stack { StackStrip(store: store, pr: pr) }
        // What there is to know before a merge, on the left; who reviews it and its labels beside it.
        VStack(alignment: .leading, spacing: z(14)) { board(pr); SideFacts(pr: pr, d: d) }
          .padding(.top, z(4))
      }
      more
    }
    .padding(.horizontal, z(6)).padding(.top, z(4)).padding(.bottom, z(10))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func board(_ pr: PR) -> some View {
    VStack(alignment: .leading, spacing: z(10)) {
      if let guide { GuideCard(guide: guide, thinking: guideThinking, mine: mine, seen: guideSeen, tint: tint, open: openSpot, openFile: openFile) }
      if let proof = store.proof(pr.id) { ProofCard(store: store, id: pr.id, proof: proof) }
      MergeBoard(pr: pr, d: d, p: p)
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

/// The code editors & IDEs Perch knows how to open a folder or file in, at a line when supported.
enum Editors {
  struct Editor: Identifiable, Equatable {
    let name: String
    let id: String
    let scheme: String?
    let appPaths: [String]
  }
  static let known: [Editor] = [
    Editor(name: "Zed", id: "dev.zed.Zed", scheme: "zed", appPaths: ["/Applications/Zed.app"]),
    Editor(name: "Zed Preview", id: "dev.zed.Zed-Preview", scheme: "zed", appPaths: ["/Applications/Zed Preview.app"]),
    Editor(name: "Cursor", id: "com.todesktop.230313mzl4w4u92", scheme: "cursor", appPaths: ["/Applications/Cursor.app"]),
    Editor(name: "VS Code", id: "com.microsoft.VSCode", scheme: "vscode", appPaths: ["/Applications/Visual Studio Code.app"]),
    Editor(name: "VS Code Insiders", id: "com.microsoft.VSCodeInsiders", scheme: "vscode-insiders", appPaths: ["/Applications/Visual Studio Code - Insiders.app"]),
    Editor(name: "Windsurf", id: "com.exafunction.windsurf", scheme: "windsurf", appPaths: ["/Applications/Windsurf.app"]),
    Editor(name: "Antigravity", id: "com.google.antigravity", scheme: "antigravity", appPaths: ["/Applications/Antigravity.app"]),
    Editor(name: "Kiro", id: "dev.kiro.desktop", scheme: "kiro", appPaths: ["/Applications/Kiro.app"]),
    Editor(name: "Trae", id: "com.trae.app", scheme: "trae", appPaths: ["/Applications/Trae.app"]),
    Editor(name: "Xcode", id: "com.apple.dt.Xcode", scheme: nil, appPaths: ["/Applications/Xcode.app"]),
    Editor(name: "WebStorm", id: "com.jetbrains.WebStorm", scheme: nil, appPaths: ["/Applications/WebStorm.app"]),
    Editor(name: "IntelliJ IDEA", id: "com.jetbrains.intellij", scheme: nil, appPaths: ["/Applications/IntelliJ IDEA.app", "/Applications/IntelliJ IDEA CE.app"]),
    Editor(name: "PyCharm", id: "com.jetbrains.pycharm", scheme: nil, appPaths: ["/Applications/PyCharm.app", "/Applications/PyCharm CE.app"]),
    Editor(name: "GoLand", id: "com.jetbrains.goland", scheme: nil, appPaths: ["/Applications/GoLand.app"]),
    Editor(name: "RustRover", id: "com.jetbrains.rustrover", scheme: nil, appPaths: ["/Applications/RustRover.app"]),
    Editor(name: "Rider", id: "com.jetbrains.rider", scheme: nil, appPaths: ["/Applications/Rider.app"]),
    Editor(name: "PhpStorm", id: "com.jetbrains.PhpStorm", scheme: nil, appPaths: ["/Applications/PhpStorm.app"]),
    Editor(name: "CLion", id: "com.jetbrains.CLion", scheme: nil, appPaths: ["/Applications/CLion.app"]),
    Editor(name: "Fleet", id: "Fleet.app", scheme: nil, appPaths: ["/Applications/Fleet.app"]),
    Editor(name: "Sublime Text", id: "com.sublimetext.4", scheme: nil, appPaths: ["/Applications/Sublime Text.app"]),
    Editor(name: "Nova", id: "com.panic.Nova", scheme: nil, appPaths: ["/Applications/Nova.app"]),
    Editor(name: "BBEdit", id: "com.barebones.bbedit", scheme: nil, appPaths: ["/Applications/BBEdit.app"]),
  ]

  private static let cacheLock = NSLock()
  nonisolated(unsafe) private static var urlCache: [String: URL] = [:]
  nonisolated(unsafe) private static var iconCache: [String: NSImage] = [:]

  /// Resolves an installed editor's bundle path cleanly from `/Applications` or `~/Applications` (zero LaunchServices IPC on boot).
  static func appURL(for ed: Editor) -> URL? {
    cacheLock.lock()
    if let hit = urlCache[ed.id] { cacheLock.unlock(); return hit }
    cacheLock.unlock()
    let fm = FileManager.default
    let homeApps = NSHomeDirectory() + "/Applications/"
    let toolboxApps = NSHomeDirectory() + "/Applications/JetBrains Toolbox/"
    for p in ed.appPaths {
      let name = (p as NSString).lastPathComponent
      for cand in [p, homeApps + name, toolboxApps + name] where fm.fileExists(atPath: cand) {
        let u = URL(fileURLWithPath: cand)
        cacheLock.lock(); urlCache[ed.id] = u; cacheLock.unlock()
        return u
      }
    }
    return nil
  }

  /// Lazily loads & caches the editor's real macOS app icon.
  static func icon(for ed: Editor) -> NSImage? {
    cacheLock.lock()
    if let hit = iconCache[ed.id] { cacheLock.unlock(); return hit }
    cacheLock.unlock()
    guard let u = appURL(for: ed) else { return nil }
    let img = NSWorkspace.shared.icon(forFile: u.path)
    cacheLock.lock(); iconCache[ed.id] = img; cacheLock.unlock()
    return img
  }

  /// Direct `/Applications`, `~/Applications`, and JetBrains Toolbox scan (avoids synchronous LaunchServices IPC on Files tab open).
  static let installed: [Editor] = known.filter { appURL(for: $0) != nil }

  @MainActor static var current: Editor? { EditorPrefs.shared.current }
  @MainActor static func choose(_ e: Editor) { EditorPrefs.shared.choose(e) }

  static func open(_ path: String, line: Int? = nil, in e: Editor) {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return }
    if let scheme = e.scheme, !isDir.boolValue, let p = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
       let url = URL(string: "\(scheme)://file\(p)" + (line.map { ":\($0)" } ?? "")) {
      NSWorkspace.shared.open(url)
    } else if let app = appURL(for: e) ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: e.id) {
      NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
  }
}

/// Reactive default IDE preference so switching editors updates the Files toolbar and every file header immediately.
@MainActor
final class EditorPrefs: ObservableObject {
  static let shared = EditorPrefs()
  @Published private(set) var chosenID: String? = UserDefaults.standard.string(forKey: "editor")
  var current: Editors.Editor? {
    if let id = chosenID, let hit = Editors.installed.first(where: { $0.id == id }) { return hit }
    return Editors.installed.first
  }
  func choose(_ e: Editors.Editor) {
    chosenID = e.id
    UserDefaults.standard.set(e.id, forKey: "editor")
  }
}

/// Visible split-action pill in the Files tab: left clicks open in your default IDE (e.g. Zed / VS Code / Cursor);
/// right chevron opens a menu of every installed IDE to open & switch your default in one click.
struct EditorOpenButton: View {
  let path: String
  let exact: Bool
  @ObservedObject private var prefs = EditorPrefs.shared
  @StateObject private var hoverLeft = Box(false)
  @StateObject private var hoverMenu = Box(false)

  var body: some View {
    if let ed = prefs.current {
      let all = Editors.installed
      HStack(spacing: 0) {
        Button { Editors.open(path, in: ed) } label: {
          HStack(spacing: z(5)) {
            if let icon = Editors.icon(for: ed) {
              Image(nsImage: icon).resizable().interpolation(.high).frame(width: z(14), height: z(14))
            } else {
              Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: Zoom.s * 10.5, weight: .semibold))
            }
            Text("Open in \(ed.name)").font(.system(size: Zoom.s * 11, weight: .semibold)).lineLimit(1)
          }
          .padding(.leading, z(9)).padding(.trailing, all.count > 1 ? z(7) : z(10))
          .frame(height: z(24))
          .foregroundStyle(.primary)
          .background(Color.primary.opacity(hoverLeft.v ? 0.08 : 0))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { Hover.set(hoverLeft, $0) }
        .help(exact ? "Open \(path) in \(ed.name)" : "Opens \(path) in \(ed.name). It is on another branch than this pull request.")

        if all.count > 1 {
          Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: z(14))
          Menu {
            Section("Open in IDE (sets default)") {
              ForEach(all) { e in
                Button {
                  prefs.choose(e)
                  Editors.open(path, in: e)
                } label: {
                  if e.id == ed.id {
                    Label("\(e.name) (Default)", systemImage: "checkmark")
                  } else {
                    Text(e.name)
                  }
                }
              }
            }
            Divider()
            Menu("Set default without opening") {
              ForEach(all) { e in
                Button { prefs.choose(e) } label: {
                  if e.id == ed.id { Label(e.name, systemImage: "checkmark") } else { Text(e.name) }
                }
              }
            }
          } label: {
            Image(systemName: "chevron.down")
              .font(.system(size: Zoom.s * 8.5, weight: .bold))
              .foregroundStyle(.secondary)
              .frame(width: z(22), height: z(24))
              .background(Color.primary.opacity(hoverMenu.v ? 0.08 : 0))
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .onHover { Hover.set(hoverMenu, $0) }
          .help("Choose another IDE or change default editor")
        }
      }
      .background(Capsule().fill(Color.primary.opacity(0.11)))
      .clipShape(Capsule())
      .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    }
  }
}

/// Per-file editor button on `FileHead` — opens at the first changed line in your default IDE,
/// with a right-click menu to open in any other installed IDE and switch default.
private struct FileEditorButton: View {
  let path: String
  let line: Int?
  @ObservedObject private var prefs = EditorPrefs.shared
  @StateObject private var h = Box(false)

  var body: some View {
    if let ed = prefs.current {
      Button { Editors.open(path, line: line, in: ed) } label: {
        Group {
          if let icon = Editors.icon(for: ed) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: z(14), height: z(14)).opacity(h.v ? 1 : 0.85)
          } else {
            Image(systemName: "arrow.up.forward.square").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary)
          }
        }
        .frame(width: z(24), height: z(24))
        .background(RoundedRectangle(cornerRadius: z(6)).fill(Color.primary.opacity(h.v ? 0.08 : 0)))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { Hover.set(h, $0) }
      .help("Open in \(ed.name)" + (line.map { " at line \($0)" } ?? "") + (Editors.installed.count > 1 ? " (right-click to switch IDE)" : ""))
      .contextMenu {
        ForEach(Editors.installed) { e in
          Button {
            prefs.choose(e)
            Editors.open(path, line: line, in: e)
          } label: {
            if e.id == ed.id { Label("Open in \(e.name) (Default)", systemImage: "checkmark") }
            else { Text("Open in \(e.name) & set default") }
          }
        }
      }
    }
  }
}

/// Active-file ring observer isolated to `FileHead` so moving the cursor never invalidates `DetailView`.
private struct FileHeadBorder: View {
  @ObservedObject private var cursor = DiffCursor.shared
  let prID: Int
  let fileIndex: Int
  var body: some View {
    RoundedRectangle(cornerRadius: z(11), style: .continuous)
      .strokeBorder(Color.accentColor.opacity(cursor.index[prID] == fileIndex ? 0.55 : 0), lineWidth: 1.5)
  }
}

struct FileHead: View {
  let file: DiffFile
  let open: Bool
  var state = "UNVIEWED"
  var notes = 0
  var prID: Int = -1
  var fileIndex: Int = -1
  var viewed: (() -> Void)? = nil
  var editTarget: (path: String, line: Int?)? = nil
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
      if let editTarget {
        FileEditorButton(path: editTarget.path, line: editTarget.line)
      }
      if let viewed { ViewedBox(state: state, toggle: viewed) }
    }
    .font(.system(size: Zoom.s * 11, weight: .semibold).monospacedDigit())
    .padding(.leading, z(10)).padding(.trailing, z(6)).frame(height: z(36))
    .plate(RoundedRectangle(cornerRadius: z(11), style: .continuous))
    .overlay { if fileIndex >= 0 { FileHeadBorder(prID: prID, fileIndex: fileIndex) } }
    .contentShape(Rectangle())
    .onTapGesture(perform: toggle)
    .padding(.top, z(4))
    .opacity(state == "VIEWED" && !open ? 0.7 : 1)
    // Solid, so the code that scrolls under a header stuck at the top does not show through it.
    .background(Color(nsColor: Tone.desk))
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
  var p: Parsed? = nil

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
    let passed = p?.passedChecks ?? d.map { $0.checks.filter { $0.rank == 2 }.count } ?? pr.checksPassed
    let failed = p?.failedChecks ?? d.map { $0.checks.filter { $0.rank == 0 }.count } ?? pr.checksFailed
    let running = p?.runningChecks ?? d.map { $0.checks.filter { $0.rank == 1 }.count } ?? pr.checksRunning
    let total = passed + failed + running
    let text = total == 0 ? "No checks" : failed > 0 ? "\(failed) failed" : running > 0 ? "\(passed) of \(total) passed" : "All \(total) passed"
    return cell("Checks", text, failed > 0 ? Status.blocked.color : nil, [(Status.approved.color, passed), (Status.blocked.color, failed), (Color.primary.opacity(0.2), running)])
  }

  private var comments: some View {
    let open: Int
    let done: Int
    let said: Int
    if let p {
      open = p.unresolvedThreads
      done = p.totalThreads - open
      said = p.commentCount
    } else {
      let threads = d?.events.flatMap(\.threads) ?? []
      open = d == nil ? pr.unresolved : threads.filter { !$0.resolved }.count
      done = d == nil ? 0 : threads.count - open
      said = d.map { $0.events.filter { !$0.body.isEmpty }.count + threads.reduce(0) { $0 + $1.notes.count } } ?? pr.comments
    }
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

/// A thin bar cut in one piece per thing counted, drawn in a single Canvas (1 node instead of 14 Capsules).
struct Segments: View {
  let parts: [(Color, Int)]

  var body: some View {
    let total = parts.reduce(0) { $0 + $1.1 }
    let n = min(total, 14)
    var colors: [Color] = []
    if n > 0 {
      for (c, k) in parts where k > 0 { colors += Array(repeating: c, count: max(1, Int((Double(k) / Double(total) * Double(n)).rounded()))) }
    }
    return Canvas { ctx, size in
      let h = size.height
      let r = h / 2
      if colors.isEmpty {
        ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: r), with: .color(Color.primary.opacity(0.1)))
        return
      }
      let gap = z(2)
      let segW = max(1, (size.width - gap * CGFloat(colors.count - 1)) / CGFloat(colors.count))
      var x: CGFloat = 0
      for c in colors {
        ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: segW, height: h), cornerRadius: r), with: .color(c))
        x += segW + gap
      }
    }
    .frame(height: z(4))
  }
}

/// Beside the merge board: who reviews it and what each said, then its labels.
struct SideFacts: View {
  let pr: PR
  let d: PRDetail?

  var body: some View {
    VStack(alignment: .leading, spacing: z(14)) {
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

}

/// Who reviews it, as faces on the state line. Each face carries what that person said: a tick, a turn back, a dot
/// for asked and not yet. The name and the state are in words on hover.
struct ReviewerFaces: View {
  let people: [PRDetail.Reviewer]

  var body: some View {
    HStack(spacing: z(6)) {
      ForEach(people.prefix(6)) { r in
        Face(login: r.login, url: r.avatar, size: 24)
          .overlay(alignment: .bottomTrailing) {
            mark(r.state).frame(width: z(13), height: z(13))
              .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
              .offset(x: z(4), y: z(3))
          }
          .help(r.login + ": " + Self.words(r.state))
          .accessibilityLabel(r.login + ", " + Self.words(r.state))
      }
      if people.count > 6 { Text("+\(people.count - 6)").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.secondary) }
    }
    .padding(.trailing, z(4))
  }

  static func words(_ state: String) -> String {
    ["APPROVED": "approved", "CHANGES_REQUESTED": "asked for changes", "REQUESTED": "asked to review, not yet", "COMMENTED": "commented", "DISMISSED": "dismissed"][state] ?? state.lowercased()
  }

  @ViewBuilder private func mark(_ state: String) -> some View {
    switch state {
    case "APPROVED": Image(systemName: "checkmark.circle.fill").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(Status.approved.color)
    case "CHANGES_REQUESTED": Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(Status.blocked.color)
    case "REQUESTED": Circle().fill(Status.waiting.color).padding(z(3))
    default: Image(systemName: "bubble.left.circle.fill").font(.system(size: Zoom.s * 11, weight: .semibold)).foregroundStyle(.secondary)
    }
  }
}

/// A label's GitHub color, from its six hex digits, lifted a little so a dark one still reads on the dark sheet.
func tagColor(_ hex: String) -> Color {
  let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
  let c = NSColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
  return Color(nsColor: c.blended(withFraction: 0.25, of: .white) ?? c)
}

/// Every picture and film of a pull request in one row at the top of its page. Uses lightweight 320px strip thumbs
/// and per-URL slots so opening a 20-image PR paints immediately without decoding 20 full 2400px screenshots.
struct PictureStrip: View {
  let urls: [String]

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(spacing: z(8)) {
        ForEach(Array(urls.enumerated()), id: \.offset) { i, url in
          PictureStripTile(urls: urls, index: i, url: url)
        }
      }
    }
    .frame(height: z(84))
  }
}

private struct PictureStripTile: View {
  let urls: [String]
  let index: Int
  let url: String
  @StateObject private var slot: PictureSlot

  init(urls: [String], index: Int, url: String) {
    self.urls = urls; self.index = index; self.url = url
    _slot = StateObject(wrappedValue: Pictures.shared.slot(for: url))
  }

  var body: some View {
    Group {
      if let img = slot.thumb ?? slot.image {
        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
          .overlay {
            if slot.video != nil {
              Image(systemName: "play.fill").font(.system(size: Zoom.s * 14, weight: .bold)).foregroundStyle(.white)
                .frame(width: z(34), height: z(34)).plate(Circle())
            }
          }
      } else {
        Color.primary.opacity(0.06)
      }
    }
    .frame(width: z(132), height: z(84), alignment: .top).clipped()
    .clipShape(RoundedRectangle(cornerRadius: z(9), style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: z(9), style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    .contentShape(Rectangle())
    .onAppear { Pictures.shared.wantThumb(url) }
    .onHover { if $0 { PhotoViewer.ready(urls, first: index) } }
    .onTapGesture { PhotoViewer.show(urls, at: index, preview: slot.video == nil ? (slot.image ?? slot.thumb) : nil) }
    .help(slot.video != nil ? "Click to play" : "Click to see it big")
  }
}
