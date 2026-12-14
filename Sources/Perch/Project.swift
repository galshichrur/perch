// The whole project of a pull request, the way an editor shows it: every file at the pull request's newest commit,
// and the text of any of them when it is asked for. Read from the copy on this Mac when it has that commit, which is
// instant, and from GitHub when it does not.
import SwiftUI

@MainActor final class ProjectTree: ObservableObject {
  static let shared = ProjectTree()

  /// Every file path of one commit, sorted. Keyed by "owner/repo@sha".
  @Published private(set) var paths: [String: [String]] = [:]
  /// Why a commit has no list: GitHub cut it short, or it could not be read.
  @Published private(set) var notes: [String: String] = [:]
  private var reading: Set<String> = []
  /// Published, so a fold that waits for its file opens the moment the file is in. Bounded at 32 files.
  @Published private(set) var texts: [String: [String]] = [:]       // "owner/repo@sha:path": its lines
  private var textOrder: [String] = []
  private var waits: [String: Task<[String]?, Never>] = [:]

  static func key(_ repo: String, _ sha: String) -> String { "\(repo)@\(sha)" }

  /// Starts reading the list of files once. The page draws again when it is in.
  func load(_ repo: String, _ sha: String, local: String) {
    let k = Self.key(repo, sha)
    guard !sha.isEmpty, paths[k] == nil, !reading.contains(k) else { return }
    reading.insert(k)
    Task {
      let (list, note) = await Self.readList(repo, sha, local: local)
      reading.remove(k)
      if let list { paths[k] = list } else { notes[k] = note ?? "The files of this project could not be read" }
    }
  }

  /// A file's lines at that commit. Read once, then kept. Nil when it is binary, gone or could not be read.
  func text(_ repo: String, _ sha: String, _ path: String, local: String) async -> [String]? {
    let k = Self.key(repo, sha) + ":" + path
    if let t = texts[k] { return t }
    if let w = waits[k] { return await w.value }
    let w = Task.detached(priority: .userInitiated) { await Self.readText(repo, sha, path, local: local) }
    waits[k] = w
    let t = await w.value
    waits[k] = nil
    if let t {
      texts[k] = t
      textOrder.removeAll { $0 == k }
      textOrder.append(k)
      while textOrder.count > 32 {
        let old = textOrder.removeFirst()
        texts[old] = nil
      }
    }
    return t
  }

  /// The lines already read, without waiting: what a view can draw this frame.
  func cached(_ repo: String, _ sha: String, _ path: String) -> [String]? { texts[Self.key(repo, sha) + ":" + path] }

  /// Puts made-up files in place, for the demo.
  func fill(_ repo: String, _ sha: String, paths list: [String], texts files: [String: String]) {
    let k = Self.key(repo, sha)
    paths[k] = list.sorted()
    for (p, t) in files { texts[k + ":" + p] = Self.lines(t) }
  }

  // MARK: Reading

  nonisolated private static let git = "/usr/bin/git"
  nonisolated private static let hasLock = NSLock()
  nonisolated(unsafe) private static var hasCache: [String: Bool] = [:]

  nonisolated private static func getHasCache(_ key: String) -> Bool? {
    hasLock.lock()
    defer { hasLock.unlock() }
    return hasCache[key]
  }
  nonisolated private static func setHasCache(_ key: String, _ val: Bool) {
    hasLock.lock()
    if hasCache.count > 256 { hasCache.removeAll(keepingCapacity: true) }
    hasCache[key] = val
    hasLock.unlock()
  }

  /// True when the copy on this Mac has the commit, so git can answer without the network. Cached per `(local, sha)`.
  nonisolated private static func has(_ local: String, _ sha: String) async -> Bool {
    guard !local.isEmpty else { return false }
    let key = local + "|" + sha
    if let hit = getHasCache(key) { return hit }
    let ok = await run(git, ["-C", local, "cat-file", "-e", sha + "^{commit}"], timeout: 10).ok
    setHasCache(key, ok)
    return ok
  }

  nonisolated private static func readList(_ repo: String, _ sha: String, local: String) async -> ([String]?, String?) {
    if await has(local, sha) {
      let r = await run(git, ["-C", local, "ls-tree", "-r", "--name-only", "-z", sha], timeout: 60)
      if r.ok { return (r.out.split(separator: "\0").map(String.init).filter { !$0.isEmpty }.sorted(), nil) }
    }
    var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/git/trees/\(sha)?recursive=1")!)
    req.setValue("bearer \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
    guard let (d, resp) = try? await GitHub.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let tree = o["tree"] as? [[String: Any]]
    else { return (nil, nil) }
    let list = tree.compactMap { $0["type"] as? String == "blob" ? $0["path"] as? String : nil }.sorted()
    // GitHub sends at most about 100,000 entries. The changed files are still all there, from the diff.
    return (list, (o["truncated"] as? Bool) == true ? "This project is too big to list in full. Every changed file is here." : nil)
  }

  nonisolated private static func readText(_ repo: String, _ sha: String, _ path: String, local: String) async -> [String]? {
    var data: Data?
    if await has(local, sha) {
      let r = await run(git, ["-C", local, "show", "\(sha):\(path)"], timeout: 30)
      if r.ok { data = Data(r.out.utf8) }
    }
    if data == nil {
      let enc = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
      var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/contents/\(enc)?ref=\(sha)")!)
      req.setValue("bearer \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
      req.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
      if let (d, resp) = try? await GitHub.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 { data = d }
    }
    // A file with a zero byte in its first part is not text. One past 2 MB is not read line by line.
    guard let data, data.count < 2_000_000, !data.prefix(8000).contains(0) else { return nil }
    return lines(String(decoding: data, as: UTF8.self))
  }

  nonisolated static func lines(_ s: String) -> [String] {
    var out: [String] = []
    s.enumerateLines { l, _ in out.append(l) }
    return out
  }
}

/// One row of the project tree as it is drawn: a folder or a file, at its depth.
struct TreeRow: Identifiable, Equatable {
  let id: String       // the path; a folder's ends in "/"
  let name: String     // a folder with one folder inside shows both, "Sources/Sync"
  let depth: Int
  let dir: Bool
  let change: Character?  // A added, M changed, D deleted, R renamed: only for files the pull request changed
  let changed: Int        // a folder: how many changed files are inside it
}

/// The folders and files of a project, built once, then walked as folders open and close.
final class TreeNode {
  let name: String
  let path: String
  var dirs: [String: TreeNode] = [:]
  var files: [String] = []
  var changed = 0
  init(_ name: String, _ path: String) { self.name = name; self.path = path }

  static func build(_ paths: [String], changed: Set<String>) -> TreeNode {
    let root = TreeNode("", "")
    for p in paths {
      var node = root
      let parts = p.split(separator: "/", omittingEmptySubsequences: true)
      let hit = changed.contains(p)
      if hit { root.changed += 1 }
      for (i, part) in parts.enumerated() {
        let s = String(part)
        if i == parts.count - 1 { node.files.append(p) } else {
          let sub = node.dirs[s] ?? { let n = TreeNode(s, node.path + s + "/"); node.dirs[s] = n; return n }()
          if hit { sub.changed += 1 }
          node = sub
        }
      }
    }
    return root
  }

  /// The rows on screen: open folders show what is inside them. A folder whose only child is a folder shares its row.
  func rows(open: Set<String>, change: [String: Character]) -> [TreeRow] {
    var out: [TreeRow] = []
    func walk(_ n: TreeNode, _ depth: Int) {
      for d in n.dirs.values.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
        var top = d, name = d.name
        while top.files.isEmpty, top.dirs.count == 1, let only = top.dirs.values.first { top = only; name += "/" + only.name }
        out.append(TreeRow(id: top.path, name: name, depth: depth, dir: true, change: nil, changed: top.changed))
        if open.contains(top.path) { walk(top, depth + 1) }
      }
      for f in n.files.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
        out.append(TreeRow(id: f, name: (f as NSString).lastPathComponent, depth: depth, dir: false, change: change[f], changed: 0))
      }
    }
    walk(self, 0)
    return out
  }

  /// Every folder that holds a changed file: the ones open when the tree first shows.
  func changedDirs() -> Set<String> {
    var out: Set<String> = []
    func walk(_ n: TreeNode) { for d in n.dirs.values where d.changed > 0 { out.insert(d.path); walk(d) } }
    walk(self)
    return out
  }
}

/// How much of one gap between changes is shown: lines under the change above it, and lines over the change below it.
struct Shown: Equatable {
  var top = 0
  var bottom = 0
  static let all = Shown(top: Int.max / 4, bottom: Int.max / 4)
  /// Lines one press shows, as on GitHub and in VS Code.
  static let step = 20
}

extension DiffFile {
  /// One change of the file, as its "@@" line says: where it starts and how long it is, on both sides.
  private struct Hunk { var oldStart: Int; var newStart: Int; var newEnd: Int; var oldEnd: Int; var lines: ArraySlice<DiffLine>; var head: String }

  private var hunks: [Hunk] {
    var out: [Hunk] = []
    var start: Int?
    func close(_ end: Int) {
      guard let s = start else { return }
      let head = lines[s].text
      let body = lines[(s + 1)..<end]
      let parts = head.split(separator: " ")
      func nums(_ i: Int) -> (Int, Int) {
        guard parts.count > i else { return (0, 0) }
        let x = parts[i].dropFirst().split(separator: ",")
        return (Int(x.first ?? "") ?? 0, x.count > 1 ? Int(x[1]) ?? 1 : 1)
      }
      let (o, oc) = nums(1), (n, nc) = nums(2)
      // A side with no lines ("-0,0") starts after line 0, so its first line is 1.
      let ns = nc == 0 ? n + 1 : n, os = oc == 0 ? o + 1 : o
      // Where it ends comes from the lines themselves, not the header, which a hand-made diff can get wrong.
      let newCount = body.filter { $0.kind != 2 }.count, oldCount = body.filter { $0.kind != 1 }.count
      out.append(Hunk(oldStart: os, newStart: ns, newEnd: ns + newCount, oldEnd: os + oldCount, lines: body, head: head))
    }
    for (i, l) in lines.enumerated() where l.kind == 3 { close(i); start = i }
    close(lines.count)
    return out
  }

  /// The lines to draw: the changes, with as much of the file around them as `shown` asks for, and a fold row in each
  /// gap that still hides lines. `text` is the whole file at the newest commit; without it the folds only offer to read it.
  func expanded(_ text: [String]?, _ shown: [Int: Shown], lang: Syntax.Lang?) -> [DiffLine] {
    let hs = hunks
    guard !hs.isEmpty, note != "Deleted", note != "Binary file" else { return lines }
    var out: [DiffLine] = []
    var fake = -1  // the lines added here are not in the diff: they count down from -1, so no id is used twice
    func line(_ n: Int, _ delta: Int) {
      guard let text, n >= 1, n <= text.count else { return }
      let t = text[n - 1]
      out.append(DiffLine(id: fake, kind: 0, old: n - delta, new: n, text: t, spans: lang.map { Syntax.paint(t, $0) } ?? [])); fake -= 1
    }
    for g in 0...hs.count {
      // The gap is the new file's lines from `from` up to, not including, `to`.
      let from = g == 0 ? 1 : hs[g - 1].newEnd
      let to = g == hs.count ? (text.map { $0.count + 1 } ?? from) : hs[g].newStart
      let delta = g == 0 ? hs[0].newStart - hs[0].oldStart : hs[g - 1].newEnd - hs[g - 1].oldEnd
      let size = max(0, to - from)
      // Key -1 is the whole file.
      let want = shown[-1] != nil ? Shown.all : shown[g] ?? Shown()
      let head = g < hs.count ? hs[g].head : ""
      if text == nil {
        // Not read yet: every gap but the one at the very end may hold lines. The fold row reads the file.
        if g < hs.count, !(g == 0 && hs[0].newStart <= 1) {
          out.append(DiffLine(id: fake, kind: 4, old: 0, new: 0, text: head, fold: Gap(gap: g, hidden: -1, top: g > 0, bottom: true))); fake -= 1
        } else if g == hs.count, note != "New file" {
          out.append(DiffLine(id: fake, kind: 4, old: 0, new: 0, text: "", fold: Gap(gap: g, hidden: -1, top: true, bottom: false))); fake -= 1
        }
      } else {
        let top = g == 0 ? 0 : min(size, want.top)
        let bottom = g == hs.count ? 0 : min(size - top, want.bottom)
        for n in from..<(from + top) { line(n, delta) }
        if size - top - bottom > 0 {
          out.append(DiffLine(id: fake, kind: 4, old: 0, new: 0, text: head, fold: Gap(gap: g, hidden: size - top - bottom, top: g > 0, bottom: g < hs.count))); fake -= 1
        }
        for n in (to - bottom)..<to where bottom > 0 { line(n, delta) }
      }
      if g < hs.count { out += hs[g].lines }
    }
    return out
  }
}

// MARK: - Folds and changed words

/// The row between two changes that hides unchanged lines. The arrows in the line number column show 20 more lines,
/// up or down, as GitHub and VS Code do. A click on the row shows more; a double click shows all of it.
struct FoldRow: View {
  let line: DiffLine
  let more: (_ up: Bool?, _ all: Bool) -> Void  // up: lines over the change below; down: lines under the change above
  @StateObject private var h = Box(false)

  var body: some View {
    let g = line.fold ?? Gap(gap: 0, hidden: -1, top: false, bottom: true)
    let small = g.hidden > 0 && g.hidden <= Shown.step
    let label = g.hidden < 0 ? "Show more of this file" : g.hidden == 1 ? "1 line hidden" : "\(g.hidden) lines hidden"
    let context = line.text.components(separatedBy: "@@").last?.trimmingCharacters(in: .whitespaces) ?? ""
    HStack(spacing: z(0)) {
      HStack(spacing: z(2)) {
        if small || (g.top != g.bottom) {
          arrow(small ? "arrow.up.and.down" : g.bottom ? "arrow.up" : "arrow.down", small ? "Show all \(g.hidden) lines" : g.bottom ? "Show 20 lines above" : "Show 20 lines below") {
            more(small ? nil : g.bottom, small)
          }
        } else {
          arrow("arrow.down", "Show 20 lines under the change above") { more(false, false) }
          arrow("arrow.up", "Show 20 lines over the change below") { more(true, false) }
        }
      }
      .frame(width: z(72), alignment: .center)
      Text(label).font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(h.v ? .primary : .secondary)
      if !context.isEmpty {
        Text(context).font(.system(size: Zoom.s * 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).padding(.leading, z(10))
      }
      Spacer(minLength: 0)
    }
    .frame(height: z(26))
    .background(Color.accentColor.opacity(h.v ? 0.12 : 0.07))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0) }
    .onTapGesture(count: 2) { more(nil, true) }
    .onTapGesture { more(small ? nil : (g.bottom ? true : false), small) }
    .help("Click to show more, double click to show all")
    .padding(.top, z(-8))
  }

  private func arrow(_ icon: String, _ help: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: icon).font(.system(size: Zoom.s * 9.5, weight: .bold)).foregroundStyle(Color.accentColor)
        .frame(width: z(26), height: z(20)).background(RoundedRectangle(cornerRadius: z(5)).fill(Color.accentColor.opacity(0.14)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).help(help)
  }
}

enum Words {
  /// In a small edit (five lines or fewer taken out and as many put in), the part of each line that differs is marked,
  /// so the eye goes to the changed words. A line rewritten end to end is left plain: marking all of it says nothing.
  static func mark(_ lines: inout [DiffLine]) {
    var i = 0
    while i < lines.count {
      guard lines[i].kind == 2 else { i += 1; continue }
      var j = i; while j < lines.count, lines[j].kind == 2 { j += 1 }
      var k = j; while k < lines.count, lines[k].kind == 1 { k += 1 }
      let gone = j - i, came = k - j
      if gone == came, gone <= 5 {
        for x in 0..<gone {
          var a = lines[i + x], b = lines[j + x]
          pair(&a, &b)
          lines[i + x] = a; lines[j + x] = b
        }
      }
      i = max(k, i + 1)
    }
  }

  private static func pair(_ a: inout DiffLine, _ b: inout DiffLine) {
    let x = Array(a.text.utf16), y = Array(b.text.utf16)
    var p = 0; while p < x.count, p < y.count, x[p] == y[p] { p += 1 }
    var s = 0; while s < x.count - p, s < y.count - p, x[x.count - 1 - s] == y[y.count - 1 - s] { s += 1 }
    let ga = x.count - p - s, gb = y.count - p - s
    // Nothing kept, or more than four fifths of the line changed: no marks.
    guard p + s > 0, Double(max(ga, gb)) <= 0.8 * Double(max(x.count, y.count)) else { return }
    if ga > 0 { a.mark = WordMark(start: p, len: ga, added: false) }
    if gb > 0 { b.mark = WordMark(start: p, len: gb, added: true) }
  }
}

// MARK: - The project rail

/// What a changed file is, in one letter, as editors mark it.
extension DiffFile {
  var letter: Character { note == "New file" ? "A" : note == "Deleted" ? "D" : note.hasPrefix("Renamed") ? "R" : "M" }
}

func letterColor(_ c: Character) -> Color {
  switch c { case "A": return Status.approved.color; case "D": return Status.blocked.color; case "R": return .accentColor; default: return Status.waiting.color }
}

/// Built trees, kept: a project of fifty thousand files is built once, not on every frame.
@MainActor final class TreeCache {
  static let shared = TreeCache()
  private var items: [String: TreeNode] = [:]
  func node(_ key: String, _ paths: [String], _ changed: Set<String>) -> TreeNode {
    let k = "\(key)|\(paths.count)|\(changed.count)|\(changed.sorted().joined(separator: ",").hashValue)"
    if let n = items[k] { return n }
    let n = TreeNode.build(paths, changed: changed)
    if items.count > 20 { items.removeAll() }
    items[k] = n
    return n
  }
}

/// The side of the Files page: the project as a tree, the changed files marked. "Changed" lists only them, "All files"
/// the whole project, so any file can be opened and read. Typing filters by name, the way Command P finds a file.
struct ProjectRail: View {
  @ObservedObject var rv: Reviewing
  @ObservedObject var project = ProjectTree.shared
  @ObservedObject private var cursor = DiffCursor.shared
  let store: PRStore
  let id: Int
  let key: String          // the project's "owner/repo@sha"
  let files: [DiffFile]
  let d: PRDetail?
  let notes: [String: Int]
  let browse: String?      // non-nil when browsing an unchanged file
  @ObservedObject var focus: Box<Int>  // a new number puts the cursor in the filter
  let go: (String) -> Void
  @StateObject private var all = Box(CommandLine.arguments.contains("--rail-all") || UserDefaults.standard.bool(forKey: "railAll"))
  @StateObject private var filter = Box("")
  @StateObject private var opened = Box(Set<String>())
  @StateObject private var closed = Box(Set<String>())
  @StateObject private var pick = Box(0)
  @FocusState private var typing: Bool

  private var current: String? { browse ?? files[safe: cursor.index[id] ?? -1]?.path }

  var body: some View {
    let changed = Dictionary(files.map { ($0.path, $0.letter) }, uniquingKeysWith: { a, _ in a })
    let paths = project.paths[key]
    VStack(alignment: .leading, spacing: z(8)) {
      TwoWay(left: "Changed \(files.count)", right: "All files", on: all.v) { all.v = $0; UserDefaults.standard.set($0, forKey: "railAll") }
        .padding(.horizontal, z(8)).padding(.top, z(8))
      HStack(spacing: z(6)) {
        Image(systemName: "magnifyingglass").font(.system(size: Zoom.s * 10, weight: .semibold)).foregroundStyle(.tertiary)
        TextField(all.v ? "Find a file" : "Filter changed files", text: $filter.v).textFieldStyle(.plain).font(.system(size: Zoom.s * 12))
          .focused($typing)
          .onSubmit { if let f = found(changed, paths).dropFirst(pick.v).first { go(f); typing = false } }
          .onKeyPress(.downArrow) { pick.v += 1; return .handled }
          .onKeyPress(.upArrow) { pick.v = max(0, pick.v - 1); return .handled }
          .onKeyPress(.escape) { filter.v = ""; typing = false; return .handled }
          .onChange(of: filter.v) { pick.v = 0 }
        if !filter.v.isEmpty {
          Button { filter.v = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary) }.buttonStyle(.plain)
        } else {
          Text("⌘P").font(.system(size: Zoom.s * 10, weight: .medium)).foregroundStyle(.quaternary)
        }
      }
      .padding(.horizontal, z(9)).frame(height: z(28))
      .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(0.06)))
      .padding(.horizontal, z(8))
      .onChange(of: focus.v) { typing = true }
      ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: z(1)) {
            if !filter.v.trimmingCharacters(in: .whitespaces).isEmpty {
              let hits = found(changed, paths)
              ForEach(Array(hits.prefix(300).enumerated()), id: \.element) { i, p in
                RailLine(row: TreeRow(id: p, name: (p as NSString).lastPathComponent, depth: 0, dir: false, change: changed[p], changed: 0),
                         dir: (p as NSString).deletingLastPathComponent, current: i == pick.v || p == current, viewed: viewed(p), notes: notes[p] ?? 0,
                         tick: changed[p] == nil ? nil : { rv.toggleViewed(store, id, p) }) { go(p) }
              }
              if hits.isEmpty { quiet("No file matches") }
            } else if all.v, paths == nil {
              if let note = project.notes[key] { quiet(note) } else { HStack { ProgressView().controlSize(.small).scaleEffect(0.6); quiet("Reading the project") } }
            } else {
              let list = all.v ? Array(Set((paths ?? []) + changed.keys)) : Array(changed.keys)
              let tree = TreeCache.shared.node(all.v ? key : key + "|changed", list, Set(changed.keys))
              let open = all.v ? tree.changedDirs().union(opened.v).subtracting(closed.v) : allDirs(tree).subtracting(closed.v)
              if all.v, let note = project.notes[key] { quiet(note) }
              ForEach(tree.rows(open: open, change: changed)) { r in
                RailLine(row: r, dir: nil, current: r.id == current, open: open.contains(r.id), viewed: viewed(r.id), notes: notes[r.id] ?? 0,
                         tick: r.change == nil ? nil : { rv.toggleViewed(store, id, r.id) }) {
                  if r.dir {
                    withAnimation(.snappy(duration: 0.18)) {
                      if open.contains(r.id) { closed.v.insert(r.id); opened.v.remove(r.id) } else { opened.v.insert(r.id); closed.v.remove(r.id) }
                    }
                  } else { go(r.id) }
                }
                .id(r.id)
              }
            }
          }
          .padding(.horizontal, z(6)).padding(.bottom, z(12))
        }
        // The file on screen stays in sight in the tree, as it does in an editor's side bar.
        .onChange(of: current) { _, c in if let c, filter.v.isEmpty { withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(c) } } }
      }
    }
  }

  private func viewed(_ p: String) -> String { rv.state(id, p, d) }

  private func quiet(_ s: String) -> some View {
    Text(s).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).padding(.horizontal, z(8)).padding(.vertical, z(6))
  }

  private func allDirs(_ n: TreeNode) -> Set<String> {
    var out: Set<String> = []
    func walk(_ x: TreeNode) { for d in x.dirs.values { out.insert(d.path); walk(d) } }
    walk(n)
    return out
  }

  /// Files whose path holds the typed letters in order, best first: the name before the folders, changed files first.
  private func found(_ changed: [String: Character], _ paths: [String]?) -> [String] {
    let q = filter.v.lowercased().filter { !$0.isWhitespace }
    guard !q.isEmpty else { return [] }
    let pool = all.v ? Array(Set((paths ?? []) + changed.keys)) : Array(changed.keys)
    var scored: [(String, Int)] = []
    for p in pool {
      let low = p.lowercased(), name = (low as NSString).lastPathComponent
      var score: Int
      if name.hasPrefix(q) { score = 0 } else if name.contains(q) { score = 1 } else if low.contains(q) { score = 2 } else {
        var it = low.makeIterator(), ok = true
        for c in q { var hit = false; while let x = it.next() { if x == c { hit = true; break } }; if !hit { ok = false; break } }
        guard ok else { continue }
        score = 3
      }
      if changed[p] != nil { score -= 4 }
      scored.append((p, score * 1000 + p.count))
    }
    return scored.sorted { $0.1 < $1.1 }.map(\.0)
  }
}

/// One line of the project rail.
private struct RailLine: View {
  let row: TreeRow
  let dir: String?   // the folder, quiet, when the list is flat
  var current = false
  var open = false
  let viewed: String
  let notes: Int
  let tick: (() -> Void)?
  let tap: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    HStack(spacing: z(5)) {
      if row.dir {
        Image(systemName: "chevron.right").font(.system(size: Zoom.s * 8, weight: .bold)).foregroundStyle(.tertiary)
          .rotationEffect(.degrees(open ? 90 : 0)).frame(width: z(10))
        Image(systemName: open ? "folder" : "folder.fill").font(.system(size: Zoom.s * 10.5)).foregroundStyle(row.changed > 0 ? Status.waiting.color.opacity(0.9) : Color.secondary.opacity(0.7))
      } else {
        Color.clear.frame(width: z(10))
        Image(systemName: Self.icon(row.name)).font(.system(size: Zoom.s * 10.5)).foregroundStyle(row.change.map(letterColor) ?? Color.secondary.opacity(0.7))
      }
      VStack(alignment: .leading, spacing: z(0)) {
        Text(row.name).font(.system(size: Zoom.s * 12, weight: row.change != nil || (row.dir && row.changed > 0) ? .medium : .regular))
          .strikethrough(row.change == "D").lineLimit(1).truncationMode(.middle)
          .foregroundStyle(viewed == "VIEWED" ? Color.secondary : row.change != nil || row.dir ? Color.primary : Color.secondary)
        if let dir, !dir.isEmpty { Text(dir).font(.system(size: Zoom.s * 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head) }
      }
      Spacer(minLength: z(2))
      if notes > 0 {
        HStack(spacing: z(2)) {
          Image(systemName: "bubble.left.fill").font(.system(size: Zoom.s * 8))
          Text("\(notes)").font(.system(size: Zoom.s * 10, weight: .semibold).monospacedDigit())
        }.foregroundStyle(.secondary)
      }
      if row.dir, row.changed > 0, !open {
        Text("\(row.changed)").font(.system(size: Zoom.s * 9.5, weight: .bold).monospacedDigit()).foregroundStyle(Status.waiting.color)
      }
      if let c = row.change {
        Text(String(c)).font(.system(size: Zoom.s * 10, weight: .bold, design: .monospaced)).foregroundStyle(letterColor(c)).frame(width: z(10))
      }
      if let tick {
        Button(action: tick) {
          Image(systemName: viewed == "VIEWED" ? "checkmark.circle.fill" : (viewed == "DISMISSED" ? "circle.dashed" : "circle"))
            .font(.system(size: Zoom.s * 11.5, weight: .medium))
            .foregroundStyle(viewed == "VIEWED" ? Color.accentColor : (viewed == "DISMISSED" ? Ask.back.color : Color.secondary.opacity(0.55)))
        }
        .buttonStyle(.plain).help(viewed == "VIEWED" ? "Viewed" : "Mark as viewed (v)")
      }
    }
    .padding(.leading, z(6) + CGFloat(row.depth) * z(12)).padding(.trailing, z(6)).frame(height: z(dir == nil ? 26 : 36))
    .background(RoundedRectangle(cornerRadius: z(6)).fill(current ? Color.accentColor.opacity(0.2) : Color.primary.opacity(h.v ? 0.06 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0) }
    .onTapGesture(perform: tap)
    .help(row.id)
  }

  /// A file's kind, from its name.
  static func icon(_ name: String) -> String {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "swift": return "swift"
    case "md", "mdx", "txt", "rst": return "doc.plaintext"
    case "json", "yml", "yaml", "toml", "plist", "xml": return "curlybraces"
    case "png", "jpg", "jpeg", "gif", "webp", "svg", "icns", "ico": return "photo"
    case "mp4", "mov", "webm": return "film"
    case "sh", "zsh", "bash": return "terminal"
    case "sql": return "cylinder"
    case "lock": return "lock"
    case "": return name.hasPrefix(".") ? "gearshape" : "doc"
    default: return "chevron.left.forwardslash.chevron.right"
    }
  }
}

/// A file's lines as drawn, with its folds opened as asked, kept until something about them changes.
/// Split pairs and split blocks are computed lazily only when side-by-side mode is requested.
final class Drawn: @unchecked Sendable {
  let path: String
  let lines: [DiffLine]
  let starts: Set<Int>  // the first line of each change: where n and p land
  var one: [CodeBlocks.Block] = []
  private var _pairs: [Pair]?
  private var _two: [CodeBlocks.Block]?

  init(path: String, lines: [DiffLine], starts: Set<Int>) {
    self.path = path
    self.lines = lines
    self.starts = starts
  }

  func ensurePairs() -> [Pair] {
    if let p = _pairs { return p }
    let p = DiffFile.pair(lines)
    _pairs = p
    return p
  }

  func blocks(split: Bool) -> [CodeBlocks.Block] {
    if !split { return one }
    if let t = _two { return t }
    let t = CodeBlocks.cut(self, path: path, split: true)
    _two = t
    return t
  }

  static func make(file f: DiffFile, text: [String]?, shown: [Int: Shown]) -> Drawn {
    let lines = (text == nil && shown.isEmpty && !f.lines.contains { $0.kind == 3 }) ? f.lines : f.expanded(text, shown, lang: Syntax.lang(f.path))
    var starts: Set<Int> = []
    var before: UInt8 = 0
    for l in lines { if (l.kind == 1 || l.kind == 2) && before != 1 && before != 2 { starts.insert(l.id) }; before = l.kind }
    let d = Drawn(path: f.path, lines: lines, starts: starts)
    d.one = CodeBlocks.cut(d, path: f.path, split: false)
    return d
  }
}

enum DrawnSource: Equatable {
  case full(String), since(SinceDiff.Range)
  var allowsPrebuilt: Bool { if case .full = self { return true }; return false }
}

@MainActor final class DrawnCache {
  static let shared = DrawnCache()
  private var items: [String: (source: DrawnSource, key: String, drawn: Drawn)] = [:]
  private var order: [String] = []

  func get(_ id: Int, _ from: DrawnSource, _ f: DiffFile, _ text: [String]?, _ shown: [Int: Shown], prebuilt: Drawn? = nil) -> Drawn {
    let slot = "\(id)|\(f.path)"
    let key = "\(f.lines.count)|\(f.lines.last?.id ?? 0)|\(text?.count ?? -1)|\(shown.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value.top):\($0.value.bottom)" }.joined(separator: ","))"
    if let hit = items[slot], hit.source == from, hit.key == key { return hit.drawn }
    let d = (text == nil && shown.isEmpty && from.allowsPrebuilt ? prebuilt : nil) ?? Drawn.make(file: f, text: text, shown: shown)
    items[slot] = (from, key, d)
    order.removeAll { $0 == slot }
    order.append(slot)
    while order.count > 64 {
      let old = order.removeFirst()
      items[old] = nil
    }
    return d
  }

  /// A whole file read to look around the changes, in runs of code, kept while it is the same file at the same commit.
  private var wholes: [String: [CodeChunk]] = [:]
  func whole(_ key: String, _ make: () -> [DiffLine]) -> [CodeChunk] {
    if let hit = wholes[key] { return hit }
    if wholes.count > 8 { wholes.removeAll() }
    let c = CodeBlocks.whole(make())
    wholes[key] = c
    return c
  }
}

extension Array {
  subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Where each file's header sits in the diff, so the page knows which file is being read.
struct HeadTops: PreferenceKey {
  static let defaultValue: [String: CGFloat] = [:]
  static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) { value.merge(nextValue()) { $1 } }
}
