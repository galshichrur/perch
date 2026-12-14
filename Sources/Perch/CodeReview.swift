// Reviewing code in Perch, the way GitHub's "Files changed" page does it, and a little quicker.
//
// What a reviewer does there, all of it here: tick each file off as viewed (the same box GitHub keeps, so the
// two never disagree), comment on a line or a range of lines, suggest a change, keep those comments waiting
// until the review is sent in one go, answer and resolve the threads others started, and read only what changed
// since the last review. The keys are the ones a reviewer keeps pressing: j and k between files, v for viewed.
import AppKit
import SwiftUI

/// A comment on a line that waits to be sent with the review.
struct Draft: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var path: String
  var line: Int
  var side: String  // RIGHT: a line of the new file, LEFT: of the old one
  var start: Int?   // the first line, when the comment is about several
  var body: String
}

/// The line where the comment box is open.
struct Spot: Equatable {
  var path: String
  var line: Int
  var side: String
  var start: Int?
  var code: String     // the lines it is about, for a suggested change
  var draft: String?   // the comment being edited, if it is one already written
}

/// The diff of what changed after your last review.
struct SinceDiff {
  struct Range: Equatable { let base, head: String }
  enum State { case loading, loaded([DiffFile]), failed(String) }
  let range: Range
  var state: State = .loading
  var files: [DiffFile] { if case .loaded(let list) = state { return list }; return [] }
  var note: String? { if case .failed(let why) = state { return why }; return nil }
  var loading: Bool { if case .loading = state { return true }; return false }
}

struct ReviewSubmission {
  let drafts: [Draft]
  let summary: String?
  func remaining(in current: [Draft]) -> [Draft] {
    let sent = Dictionary(drafts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return current.filter { sent[$0.id] != $0 }
  }
}

/// Active file index while navigating or scrolling a diff. Kept out of `Reviewing` so moving between
/// files only updates `ProjectRail` and the two affected file headers, never the whole diff or PR list.
@MainActor
final class DiffCursor: ObservableObject {
  static let shared = DiffCursor()
  @Published var index: [Int: Int] = [:]
}

/// Draft comment counts per PR, separated from `Reviewing` so diff review actions never invalidate `PRList`.
@MainActor
final class DraftCounts: ObservableObject {
  static let shared = DraftCounts()
  @Published var counts: [Int: Int] = [:]
  func sync(from drafts: [Int: [Draft]]) {
    var next: [Int: Int] = [:]
    for (k, v) in drafts where !v.isEmpty { next[k] = v.count }
    if counts != next { counts = next }
  }
}

struct ViewedMark {
  enum Completion { case sendNext, done, failed }
  private var confirmed: Bool?
  private var pending: Bool?
  private(set) var at = Date.distantPast
  var value: Bool? { pending ?? confirmed }
  var writing: Bool { pending != nil }

  mutating func request(_ target: Bool) -> Bool {
    let start = !writing
    pending = target
    return start
  }

  mutating func complete(_ target: Bool, success: Bool) -> Completion {
    if success { confirmed = target; at = Date() }
    guard pending == target else { return .sendNext }
    pending = nil
    return success ? .done : .failed
  }
}

@MainActor
final class Reviewing: ObservableObject {
  static let shared = Reviewing()
  private static let file = Config.supportDir.appendingPathComponent("drafts.json")
  private struct Saved: Codable { var drafts: [Int: [Draft]]; var summary: [Int: String] }

  /// Comments not sent yet, by pull request. Kept on disk, so a quit or a crash loses none of them.
  @Published var drafts: [Int: [Draft]] = [:] { didSet { DraftCounts.shared.sync(from: drafts); save() } }
  /// The words of a review being written, by pull request.
  var summary: [Int: String] = [:] { didSet { save() } }
  /// A Viewed box ticked here, until GitHub's own copy has caught up with it.
  @Published private var viewed: [Int: [String: ViewedMark]] = [:]
  @Published var spot: [Int: Spot] = [:]
  /// The line clicked first. A shift-click on a second line makes the comment about all the lines between.
  var anchor: [Int: (path: String, line: Int, side: String)] = [:]
  /// Your choice between every change and the ones since your review. Unset follows the pull request.
  @Published var since: [Int: Bool] = [:]
  @Published var sinceFiles: [Int: SinceDiff] = [:]
  @Published var split = !demo && UserDefaults.standard.bool(forKey: "splitDiff") { didSet { if !demo { UserDefaults.standard.set(split, forKey: "splitDiff") } } }
  @Published var finishing: Int?
  @Published var sending: Set<Int> = []
  @Published var busy: Set<String> = []  // threads being answered or resolved

  private init() {
    guard !demo, let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
    drafts = s.drafts.filter { !$0.value.isEmpty }
    summary = s.summary
    DraftCounts.shared.sync(from: drafts)
  }

  private func save() {
    guard !demo, let d = try? JSONEncoder().encode(Saved(drafts: drafts.filter { !$0.value.isEmpty }, summary: summary.filter { !$0.value.isEmpty })) else { return }
    try? d.write(to: Self.file, options: .atomic)
  }

  // MARK: Viewed

  /// VIEWED, UNVIEWED or DISMISSED: viewed once, and changed since.
  func state(_ id: Int, _ path: String, _ d: PRDetail?) -> String {
    if let mark = viewed[id]?[path], mark.writing || mark.at > (d?.fetched ?? .distantPast), let value = mark.value {
      return value ? "VIEWED" : "UNVIEWED"
    }
    return d?.viewed?[path] ?? "UNVIEWED"
  }

  func viewedCount(_ id: Int, _ files: [DiffFile], _ d: PRDetail?) -> Int { files.filter { state(id, $0.path, d) == "VIEWED" }.count }

  /// Ticks the box, or clears it. GitHub hears about it too, so the website shows the same.
  func toggleViewed(_ store: PRStore, _ id: Int, _ path: String) {
    let d = store.details[id]
    let target = state(id, path, d) != "VIEWED"
    var mark = viewed[id]?[path] ?? ViewedMark()
    let start = mark.request(target)
    viewed[id, default: [:]][path] = mark
    Feel.play(.step)
    guard start else { return }
    guard !demo, let node = d?.nodeId, !node.isEmpty else {
      _ = viewed[id]?[path]?.complete(target, success: true)
      return
    }
    Task {
      while let desired = viewed[id]?[path]?.value {
        let action = desired ? "markFileAsViewed" : "unmarkFileAsViewed"
        let query = "mutation($id:ID!,$p:String!){\(action)(input:{pullRequestId:$id,path:$p}){clientMutationId}}"
        let result = await GitHub.call(query, ["id": node, "p": path])
        let completion = viewed[id]?[path]?.complete(desired, success: result.data != nil && result.error == nil)
        if completion == .failed { store.flash("GitHub did not take the Viewed mark") }
        if completion != .sendNext { break }
      }
    }
  }

  // MARK: Since your review

  /// True when there is something newer than your last review to show apart.
  func canSince(_ d: PRDetail?) -> Bool {
    guard let d, let old = d.myLastOid, let head = d.headOid else { return false }
    return old != head
  }
  /// Showing only the changes since your review. On by itself when the author changed it after you looked.
  func showsSince(_ id: Int, _ pr: PR?, _ d: PRDetail?) -> Bool {
    guard canSince(d) else { return false }
    return since[id] ?? (pr?.ask == .back)
  }

  func loadSince(_ store: PRStore, _ id: Int) {
    guard let d = store.details[id], let old = d.myLastOid, let head = d.headOid, old != head else { return }
    let range = SinceDiff.Range(base: old, head: head)
    guard sinceFiles[id]?.range != range else { return }
    sinceFiles[id] = SinceDiff(range: range)
    if demo {
      // In the pictures: the author changed one file after your review.
      sinceFiles[id] = SinceDiff(range: range, state: .loaded(Array(store.parsed[id]?.files.prefix(1) ?? [])))
      return
    }
    let repo = Repos.repo(of: id)
    Task.detached(priority: .userInitiated) {
      let r = await GitHub.compare(repo, old, head)
      let result = r.text.map { SinceDiff.State.loaded(DiffFile.parse($0)) } ?? .failed(r.note ?? "The changes could not be read")
      await MainActor.run {
        guard self.sinceFiles[id]?.range == range else { return }
        self.sinceFiles[id]?.state = result
        if r.text == nil { self.since[id] = false }
      }
    }
  }

  // MARK: Comments on lines

  /// The comment box opens on a line. With shift held, it covers every line since the one clicked before.
  func pick(_ id: Int, _ file: DiffFile, _ line: DiffLine, side: String, shift: Bool) {
    let n = side == "LEFT" ? line.old : line.new
    guard n > 0 else { return }
    var start: Int?
    if shift, let a = anchor[id], a.path == file.path, a.side == side, a.line != n { start = min(a.line, n) }
    let end = start == nil ? n : max(anchor[id]?.line ?? n, n)
    let code = file.lines.filter { l in
      let k = side == "LEFT" ? l.old : l.new
      return l.kind != 3 && k >= (start ?? end) && k <= end && (side == "LEFT" ? l.kind != 1 : l.kind != 2)
    }.map(\.text).joined(separator: "\n")
    anchor[id] = (file.path, n, side)
    spot[id] = Spot(path: file.path, line: end, side: side, start: start, code: code)
  }

  func add(_ id: Int, _ s: Spot, _ body: String) {
    if let old = s.draft, let i = drafts[id]?.firstIndex(where: { $0.id == old }) { drafts[id]?[i].body = body }
    else { drafts[id, default: []].append(Draft(path: s.path, line: s.line, side: s.side, start: s.start, body: body)) }
    spot[id] = nil
    Feel.play(.step)
  }

  func remove(_ id: Int, _ draft: String) { drafts[id]?.removeAll { $0.id == draft } }

  func edit(_ id: Int, _ x: Draft, code: String) {
    spot[id] = Spot(path: x.path, line: x.line, side: x.side, start: x.start, code: code, draft: x.id)
  }

  /// One comment, sent now, on its own: GitHub's "Add single comment".
  func commentNow(_ store: PRStore, _ id: Int, _ s: Spot, _ body: String) async -> Bool {
    let ok = await store.review(id, "COMMENT", "", drafts: [Draft(path: s.path, line: s.line, side: s.side, start: s.start, body: body)])
    if ok, spot[id] == s { spot[id] = nil }
    return ok
  }

  /// Sends the review: its words, the verdict, and every comment that waited for it.
  func submit(_ store: PRStore, _ id: Int, event: String, text: String) async -> Bool {
    guard sending.insert(id).inserted else { return false }
    defer { sending.remove(id) }
    let submission = ReviewSubmission(drafts: drafts[id] ?? [], summary: summary[id])
    let originalSpot = spot[id]
    guard await store.review(id, event, text, drafts: submission.drafts) else { return false }
    let remaining = submission.remaining(in: drafts[id] ?? [])
    drafts[id] = remaining.isEmpty ? nil : remaining
    if summary[id] == submission.summary {
      summary[id] = nil
      if finishing == id { finishing = nil }
    }
    if spot[id] == originalSpot { spot[id] = nil }
    return true
  }

  // MARK: Threads

  func reply(_ store: PRStore, _ id: Int, thread: String, _ body: String) async -> Bool {
    if demo { store.flash("Reply sent"); return true }
    guard busy.insert(thread).inserted else { return false }
    defer { busy.remove(thread) }
    let r = await GitHub.call("mutation($t:ID!,$b:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$t,body:$b}){comment{id}}}", ["t": thread, "b": body])
    guard r.data?["addPullRequestReviewThreadReply"] is [String: Any] else {
      store.flash(r.error?.lowercased().contains("pending") == true ? "Send or delete your review started on GitHub first" : "The reply was not sent")
      return false
    }
    Feel.play(.sent)
    store.warm(id, stamp: store.details[id]?.stamp ?? "", first: true, force: true)
    return true
  }

  func resolve(_ store: PRStore, _ id: Int, thread: String, _ on: Bool) async {
    if demo { store.flash(on ? "Resolved" : "Opened again"); return }
    guard busy.insert(thread).inserted else { return }
    defer { busy.remove(thread) }
    let q = on ? "mutation($t:ID!){resolveReviewThread(input:{threadId:$t}){thread{id}}}" : "mutation($t:ID!){unresolveReviewThread(input:{threadId:$t}){thread{id}}}"
    let r = await GitHub.call(q, ["t": thread])
    guard r.error == nil, r.data != nil else { store.flash("GitHub did not take it"); return }
    Feel.play(.step)
    store.warm(id, stamp: store.details[id]?.stamp ?? "", first: true, force: true)
  }
}

// MARK: - Syntax colors

/// A light coloring of code by its kind of word: enough to read a diff the way it reads in an editor, done once
/// when the diff is read, off the main thread.
enum Syntax {
  enum Kind: UInt8 { case key = 0, str = 1, com = 2, num = 3, type = 4, fn = 5 }
  struct Lang: Sendable { var words: Set<String>; var line: [[UInt16]]; var block: Bool }

  private static let cWords: Set<String> = [
    "func", "let", "var", "if", "else", "guard", "return", "for", "while", "in", "switch", "case", "default", "break", "continue",
    "struct", "class", "enum", "protocol", "extension", "import", "init", "self", "Self", "super", "nil", "true", "false", "static",
    "private", "public", "internal", "fileprivate", "final", "override", "mutating", "async", "await", "throws", "throw", "try", "catch",
    "do", "some", "any", "where", "as", "is", "defer", "typealias", "const", "function", "export", "from", "new", "this", "null",
    "undefined", "typeof", "instanceof", "interface", "type", "implements", "extends", "package", "go", "chan", "map", "range", "fn",
    "pub", "mut", "impl", "trait", "use", "mod", "match", "loop", "crate", "void", "int", "bool", "char", "float", "double", "long",
    "unsigned", "signed", "sizeof", "goto", "volatile", "yield", "val", "fun", "object", "when", "readonly", "declare", "namespace",
    "abstract", "delete", "of", "lazy", "weak", "unowned", "inout", "operator", "get", "set", "didSet", "willSet", "@MainActor",
  ]
  private static let scriptWords: Set<String> = [
    "def", "class", "if", "elif", "else", "for", "while", "in", "return", "import", "from", "as", "with", "try", "except", "finally",
    "raise", "pass", "break", "continue", "lambda", "yield", "None", "True", "False", "and", "or", "not", "is", "global", "async",
    "await", "self", "end", "do", "then", "fi", "done", "case", "esac", "function", "local", "export", "echo", "unless", "module",
    "require", "nil", "true", "false", "null", "elsif", "begin", "rescue", "ensure",
  ]
  private static let sqlWords: Set<String> = [
    "select", "from", "where", "insert", "into", "update", "delete", "create", "table", "alter", "drop", "join", "left", "right",
    "inner", "outer", "on", "and", "or", "not", "null", "as", "order", "by", "group", "having", "limit", "values", "set", "index",
    "SELECT", "FROM", "WHERE", "INSERT", "INTO", "UPDATE", "DELETE", "CREATE", "TABLE", "ALTER", "DROP", "JOIN", "LEFT", "ON", "AND",
    "OR", "NOT", "NULL", "AS", "ORDER", "BY", "GROUP", "LIMIT", "VALUES", "SET", "INDEX", "local", "function", "end", "then", "if",
    "return", "else", "elseif", "nil", "true", "false",
  ]

  static func lang(_ path: String) -> Lang? {
    let name = (path as NSString).lastPathComponent.lowercased()
    let ext = (path as NSString).pathExtension.lowercased()
    if name == "dockerfile" || name == "makefile" { return Lang(words: scriptWords, line: [[35]], block: false) }
    switch ext {
    case "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "go", "rs", "java", "kt", "kts", "c", "h", "cc", "cpp", "hpp", "m", "mm",
         "cs", "scala", "dart", "php", "css", "scss", "less", "zig", "vue", "svelte":
      return Lang(words: cWords, line: [[47, 47]], block: true)
    case "py", "rb", "sh", "bash", "zsh", "fish", "pl", "r", "toml", "yml", "yaml", "ex", "exs", "nix", "conf", "ini", "tf":
      return Lang(words: scriptWords, line: [[35]], block: false)
    case "sql", "lua", "hs":
      return Lang(words: sqlWords, line: [[45, 45]], block: false)
    case "json", "jsonc":
      return Lang(words: ["true", "false", "null"], line: [], block: false)
    default:
      return nil
    }
  }

  /// GitHub syntax colors (light, dark) indexed by `Kind.rawValue` (0...5).
  static let rgb: [(light: UInt32, dark: UInt32)] = [
    (0xCF222E, 0xFF7B72), // key
    (0x0A3069, 0xA5D6FF), // str
    (0x6E7781, 0x8B949E), // com
    (0x0550AE, 0x79C0FF), // num
    (0x953800, 0xFFA657), // type
    (0x8250DF, 0xD2A8FF), // fn
  ]

  @inline(__always) private static func isAlpha(_ u: UInt16) -> Bool { (u >= 65 && u <= 90) || (u >= 97 && u <= 122) }
  @inline(__always) private static func isUpper(_ u: UInt16) -> Bool { u >= 65 && u <= 90 }
  @inline(__always) private static func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
  @inline(__always) private static func isHex(_ u: UInt16) -> Bool { isDigit(u) || (u >= 65 && u <= 70) || (u >= 97 && u <= 102) }
  @inline(__always) private static func isIdentCont(_ u: UInt16) -> Bool { isAlpha(u) || isDigit(u) || u == 95 }

  /// Fast UTF-16 offset tokenizer emitting lightweight `CodeSpan`s (zero `AttributedString` / `Character` overhead).
  static func paint(_ s: String, _ l: Lang) -> [CodeSpan] {
    let c = Array(s.utf16)
    let n = c.count
    guard n > 0 else { return [] }
    var out: [CodeSpan] = []
    out.reserveCapacity(12)
    @inline(__always) func at(_ i: Int, _ p: [UInt16]) -> Bool {
      guard i + p.count <= n else { return false }
      for j in 0..<p.count where c[i + j] != p[j] { return false }
      return true
    }
    var i = 0
    while i < n {
      let ch = c[i]
      if !l.line.isEmpty, l.line.contains(where: { at(i, $0) }) {
        out.append(CodeSpan(start: i, len: n - i, kind: Kind.com.rawValue))
        break
      }
      if l.block, ch == 47, i + 1 < n, c[i + 1] == 42 { // "/*"
        var j = i + 2
        while j + 1 < n, !(c[j] == 42 && c[j + 1] == 47) { j += 1 }
        j = min(n, j + 2)
        out.append(CodeSpan(start: i, len: j - i, kind: Kind.com.rawValue))
        i = j; continue
      }
      if ch == 34 || ch == 39 || ch == 96 { // '"', '\'', '`'
        var j = i + 1
        while j < n, c[j] != ch { if c[j] == 92 { j += 1 }; j += 1 }
        j = min(n, j + 1)
        out.append(CodeSpan(start: i, len: j - i, kind: Kind.str.rawValue))
        i = j; continue
      }
      if isDigit(ch), i == 0 || !(isAlpha(c[i - 1]) || c[i - 1] == 95) {
        var j = i
        while j < n, isHex(c[j]) || c[j] == 46 || c[j] == 95 || c[j] == 120 { j += 1 }
        out.append(CodeSpan(start: i, len: j - i, kind: Kind.num.rawValue))
        i = j; continue
      }
      if isAlpha(ch) || ch == 95 || ch == 64 || ch == 36 { // letter, '_', '@', '$'
        var j = i + 1
        while j < n, isIdentCont(c[j]) { j += 1 }
        let w = String(utf16CodeUnits: Array(c[i..<j]), count: j - i)
        if l.words.contains(w) { out.append(CodeSpan(start: i, len: j - i, kind: Kind.key.rawValue)) }
        else if isUpper(ch) { out.append(CodeSpan(start: i, len: j - i, kind: Kind.type.rawValue)) }
        else if j < n, c[j] == 40 { out.append(CodeSpan(start: i, len: j - i, kind: Kind.fn.rawValue)) }
        i = j; continue
      }
      i += 1
    }
    return out
  }
}

// MARK: - Small parts

/// How much of the pull request you have looked at.
struct ViewedRing: View {
  let done: Int
  let total: Int
  var size: CGFloat = 14

  var body: some View {
    let all = total > 0 && done >= total
    ZStack {
      Circle().stroke(Color.primary.opacity(0.14), lineWidth: z(2))
      Circle().trim(from: 0, to: total == 0 ? 0 : CGFloat(done) / CGFloat(total))
        .stroke(all ? Status.approved.color : Color.accentColor, style: StrokeStyle(lineWidth: z(2), lineCap: .round))
        .rotationEffect(.degrees(-90))
      if all { Image(systemName: "checkmark").font(.system(size: Zoom.s * size * 0.5, weight: .heavy)).foregroundStyle(Status.approved.color) }
    }
    .frame(width: z(size), height: z(size))
    .animation(.snappy(duration: 0.25), value: done)
  }
}

/// Minimalistic viewed toggle at the end of a file's header (icon-only, keeping `v` shortcut without text clutter).
struct ViewedBox: View {
  let state: String
  let toggle: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    let on = state == "VIEWED"
    Button(action: toggle) {
      Image(systemName: on ? "checkmark.circle.fill" : "checkmark.circle")
        .font(.system(size: Zoom.s * 12.5, weight: .medium))
        .foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(h.v ? 0.9 : 0.45))
        .frame(width: z(24), height: z(24))
        .background(Circle().fill(Color.primary.opacity(h.v ? 0.08 : 0)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain).onHover { Hover.set(h, $0) }
    .help(state == "DISMISSED" ? "Changed since you viewed it. Click again once read (v)" : on ? "Marked viewed — click to undo (v)" : "Mark as viewed and fold (v)")
  }
}

/// A small switch between two ways of showing the same thing.
struct TwoWay: View {
  let left: String
  let right: String
  let on: Bool  // the right one is picked
  let pick: (Bool) -> Void

  var body: some View {
    HStack(spacing: z(2)) {
      part(left, !on) { pick(false) }
      part(right, on) { pick(true) }
    }
    .padding(z(2))
    .background(Capsule().fill(Color.primary.opacity(0.07)))
  }

  private func part(_ t: String, _ sel: Bool, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Text(t).font(.system(size: Zoom.s * 11, weight: .semibold)).foregroundStyle(sel ? Color.primary : Color.secondary)
        .padding(.horizontal, z(10)).frame(height: z(22))
        .background { if sel { Capsule().fill(Color.primary.opacity(0.12)) } }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}

/// An icon that switches something on and off.
struct ToolIcon: View {
  let icon: String
  var on = false
  let help: String
  let run: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: run) {
      Image(systemName: icon).font(.system(size: Zoom.s * 11.5, weight: .semibold))
        .foregroundStyle(on ? Color.accentColor : Color.secondary)
        .frame(width: z(26), height: z(24))
        .background(RoundedRectangle(cornerRadius: z(7)).fill(on ? Color.accentColor.opacity(0.14) : Color.primary.opacity(h.v ? 0.08 : 0)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { Hover.set(h, $0) }.help(help)
  }
}

// MARK: - The file list at the side

/// Every file of the change, at the side of the diff: what is viewed, where the comments are, and a click to go there.
struct FileRail: View {
  @ObservedObject var rv: Reviewing
  @ObservedObject private var cursor = DiffCursor.shared
  let store: PRStore
  let id: Int
  let files: [DiffFile]
  let d: PRDetail?
  let notes: [String: Int]  // comments by path, threads and the ones waiting
  let go: (Int) -> Void
  @StateObject private var filter = Box("")

  var body: some View {
    let cur = cursor.index[id] ?? -1
    let q = filter.v.trimmingCharacters(in: .whitespaces).lowercased()
    VStack(alignment: .leading, spacing: z(6)) {
      HStack(spacing: z(6)) {
        Image(systemName: "line.3.horizontal.decrease").font(.system(size: Zoom.s * 10, weight: .semibold)).foregroundStyle(.tertiary)
        TextField("Filter files", text: $filter.v).textFieldStyle(.plain).font(.system(size: Zoom.s * 12))
      }
      .padding(.horizontal, z(9)).frame(height: z(28))
      .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(0.06)))
      .padding(.horizontal, z(8)).padding(.top, z(8))
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: z(1)) {
          ForEach(Array(files.enumerated()), id: \.element.id) { i, f in
            if q.isEmpty || f.path.lowercased().contains(q) {
              RailRow(file: f, state: rv.state(id, f.path, d), notes: notes[f.path] ?? 0, current: i == cur,
                      tick: { rv.toggleViewed(store, id, f.path) }, open: { go(i) })
            }
          }
        }
        .padding(.horizontal, z(6)).padding(.bottom, z(12))
      }
    }
  }
}

private struct RailRow: View {
  let file: DiffFile
  let state: String
  let notes: Int
  let current: Bool
  let tick: () -> Void
  let open: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    let name = (file.path as NSString).lastPathComponent
    let dir = (file.path as NSString).deletingLastPathComponent
    HStack(spacing: z(7)) {
      Button(action: tick) {
        Image(systemName: state == "VIEWED" ? "checkmark.circle.fill" : (state == "DISMISSED" ? "circle.dashed" : "circle"))
          .font(.system(size: Zoom.s * 12, weight: .medium))
          .foregroundStyle(state == "VIEWED" ? Color.accentColor : (state == "DISMISSED" ? Ask.back.color : Color.secondary.opacity(0.6)))
      }
      .buttonStyle(.plain).help(state == "VIEWED" ? "Viewed" : "Mark as viewed")
      VStack(alignment: .leading, spacing: z(0)) {
        Text(name).font(.system(size: Zoom.s * 12, weight: current ? .semibold : .medium)).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(state == "VIEWED" ? Color.secondary : Color.primary)
        if !dir.isEmpty { Text(dir).font(.system(size: Zoom.s * 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head) }
      }
      Spacer(minLength: z(2))
      if notes > 0 {
        HStack(spacing: z(2)) {
          Image(systemName: "bubble.left.fill").font(.system(size: Zoom.s * 8))
          Text("\(notes)").font(.system(size: Zoom.s * 10, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(.secondary)
      }
      Text(file.note == "Deleted" ? "−" : file.note == "New file" ? "+" : "")
        .font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(file.note == "Deleted" ? Status.blocked.color : Status.approved.color)
    }
    .padding(.horizontal, z(7)).padding(.vertical, z(5))
    .background(RoundedRectangle(cornerRadius: z(7)).fill(Color.primary.opacity(current ? 0.11 : h.v ? 0.06 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0) }
    .onTapGesture(perform: open)
    .help(file.path)
  }
}

// MARK: - Comments in the diff

/// What hangs under one line of the diff: the threads already there, your waiting comments, and the comment box.
struct LineNotes: View {
  @ObservedObject var rv: Reviewing
  let store: PRStore
  let id: Int
  let file: DiffFile
  let threads: [PRDetail.Thread]
  let drafts: [Draft]
  let box: Spot?
  let parsed: Parsed?

  var body: some View {
    VStack(alignment: .leading, spacing: z(8)) {
      ForEach(threads) { t in
        if let parsed { ThreadView(thread: t, parsed: parsed, act: ThreadAct(store: store, id: id), inDiff: true) }
      }
      ForEach(drafts) { x in
        if box?.draft != x.id { DraftCard(draft: x, edit: { rv.edit(id, x, code: code(x)) }, delete: { rv.remove(id, x.id) }) }
      }
      if let box { LineComposer(rv: rv, store: store, id: id, spot: box, text: drafts.first { $0.id == box.draft }?.body ?? "") }
    }
    .padding(.horizontal, z(12)).padding(.vertical, z(10))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.025))
    .padding(.top, z(-8))
  }

  private func code(_ x: Draft) -> String {
    file.lines.filter { l in
      let k = x.side == "LEFT" ? l.old : l.new
      return l.kind != 3 && k >= (x.start ?? x.line) && k <= x.line && (x.side == "LEFT" ? l.kind != 1 : l.kind != 2)
    }.map(\.text).joined(separator: "\n")
  }
}

/// A comment you wrote that waits for the review to be sent.
struct DraftCard: View {
  let draft: Draft
  let edit: () -> Void
  let delete: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: z(6)) {
      HStack(spacing: z(6)) {
        Text("Pending").font(.system(size: Zoom.s * 10, weight: .semibold)).foregroundStyle(Ask.back.color)
          .padding(.horizontal, z(6)).frame(height: z(17))
          .background(Capsule().fill(Ask.back.color.opacity(0.14)))
        if let s = draft.start { Text("Lines \(s) to \(draft.line)").font(.system(size: Zoom.s * 10.5)).foregroundStyle(.secondary) }
        Spacer()
        Button("Edit", action: edit).buttonStyle(.plain).font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
        Button(action: delete) { Image(systemName: "trash").font(.system(size: Zoom.s * 10.5)) }
          .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete this comment")
      }
      NoteBody(text: draft.body, code: nil)
    }
    .padding(z(10))
    .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Tone.well))
    .overlay(RoundedRectangle(cornerRadius: z(10), style: .continuous).strokeBorder(Ask.back.color.opacity(0.35), lineWidth: 1))
  }
}

/// Bounded Markdown cache for `NoteBody` so comments are never re-parsed during SwiftUI view passes.
@MainActor
private enum NoteMarkdownCache {
  private static var items: [String: [MDBlock]] = [:]
  private static var order: [String] = []
  static func parse(_ s: String) -> [MDBlock] {
    if let hit = items[s] { return hit }
    let parsed = Markdown.parse(s)
    items[s] = parsed
    order.append(s)
    if order.count > 128 {
      let old = order.removeFirst()
      items[old] = nil
    }
    return parsed
  }
}

/// The text of a comment. A suggested change shows as one: the lines it takes out and the ones it puts in.
struct NoteBody: View {
  let text: String
  let code: String?  // the lines the comment is on, for the "before" side of a suggestion

  var body: some View {
    let body = text
    if let r = body.range(of: "```suggestion") {
      let rest = body[r.upperBound...]
      let start = rest.firstIndex(of: "\n").map { rest.index(after: $0) } ?? rest.endIndex
      let end = rest[start...].range(of: "```")
      let new = String(rest[start..<(end?.lowerBound ?? rest.endIndex)]).trimmingCharacters(in: .newlines)
      let before = String(body[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      let after = end.map { String(rest[$0.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
      VStack(alignment: .leading, spacing: z(6)) {
        if !before.isEmpty { MarkdownView(blocks: NoteMarkdownCache.parse(before)) }
        VStack(alignment: .leading, spacing: 0) {
          Label("Suggested change", systemImage: "plus.forwardslash.minus").font(.system(size: Zoom.s * 10.5, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, z(9)).frame(height: z(24))
          if let code, !code.isEmpty {
            ForEach(Array(code.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, l in codeLine("−", String(l), Status.blocked.color) }
          }
          ForEach(Array(new.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, l in codeLine("+", String(l), Status.approved.color) }
        }
        .padding(.bottom, z(4))
        .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: z(8), style: .continuous))
        if !after.isEmpty { MarkdownView(blocks: NoteMarkdownCache.parse(after)) }
      }
    } else {
      MarkdownView(blocks: NoteMarkdownCache.parse(body))
    }
  }

  private func codeLine(_ mark: String, _ t: String, _ c: Color) -> some View {
    HStack(spacing: z(6)) {
      Text(mark).foregroundStyle(c).frame(width: z(12))
      Text(t).lineLimit(1)
    }
    .font(.system(size: Zoom.s * 11, design: .monospaced))
    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, z(8)).frame(height: z(18))
    .background(c.opacity(0.13))
  }
}

/// The box to write a comment on a line.
struct LineComposer: View {
  @ObservedObject var rv: Reviewing
  let store: PRStore
  let id: Int
  let spot: Spot
  @StateObject private var text: Box<String>
  @StateObject private var sending = Box(false)
  @FocusState private var focused: Bool

  init(rv: Reviewing, store: PRStore, id: Int, spot: Spot, text: String) {
    self.rv = rv; self.store = store; self.id = id; self.spot = spot
    _text = StateObject(wrappedValue: Box(text))
  }

  var body: some View {
    let words = text.v.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: z(8)) {
      HStack(spacing: z(6)) {
        Text(spot.start.map { "Comment on lines \($0) to \(spot.line)" } ?? "Comment on line \(spot.line)")
          .font(.system(size: Zoom.s * 11, weight: .semibold)).foregroundStyle(.secondary)
        if spot.start == nil { Text("Shift-click another line for a range").font(.system(size: Zoom.s * 10.5)).foregroundStyle(.tertiary) }
        Spacer()
        if !spot.code.isEmpty, spot.side == "RIGHT" {
          Button {
            text.v += (text.v.isEmpty || text.v.hasSuffix("\n") ? "" : "\n") + "```suggestion\n" + spot.code + "\n```\n"
            focused = true
          } label: {
            Label("Suggest a change", systemImage: "plus.forwardslash.minus").font(.system(size: Zoom.s * 11, weight: .medium))
          }
          .buttonStyle(.plain).foregroundStyle(.secondary).help("Write the lines as they should be. The author can take them with one click on GitHub.")
        }
      }
      TextEditor(text: $text.v).font(.system(size: Zoom.s * 13)).scrollContentBackground(.hidden)
        .focused($focused)
        .frame(minHeight: z(60), maxHeight: z(220)).padding(z(6))
        .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: z(9), style: .continuous).strokeBorder(Color.accentColor.opacity(focused ? 0.6 : 0.2), lineWidth: 1))
        .overlay(alignment: .topLeading) {
          if text.v.isEmpty { Text("Leave a comment").font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).padding(.horizontal, z(11)).padding(.vertical, z(6)).allowsHitTesting(false) }
        }
      HStack(spacing: z(8)) {
        Text("Markdown works").font(.system(size: Zoom.s * 10.5)).foregroundStyle(.tertiary)
        Spacer()
        Button("Cancel") { rv.spot[id] = nil }.buttonStyle(.plain).font(.system(size: Zoom.s * 11.5, weight: .medium)).foregroundStyle(.secondary)
          .keyboardShortcut(.cancelAction)
        if spot.draft == nil {
          pill("Comment now", primary: false, off: words.isEmpty || sending.v) {
            sending.v = true
            Task { _ = await rv.commentNow(store, id, spot, words); sending.v = false }
          }
          .help("Send this one comment now, on its own")
        }
        pill(spot.draft == nil ? (rv.drafts[id]?.isEmpty ?? true ? "Start a review" : "Add to review") : "Save", primary: true, off: words.isEmpty) {
          rv.add(id, spot, words)
        }
        .keyboardShortcut(.return, modifiers: .command)
        .help("Keep it with your review, and send them all together (⌘↩)")
      }
    }
    .padding(z(10))
    .background(RoundedRectangle(cornerRadius: z(11), style: .continuous).fill(Tone.well))
    .onAppear { DispatchQueue.main.async { focused = true } }
  }

  private func pill(_ t: String, primary: Bool, off: Bool, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Text(t).font(.system(size: Zoom.s * 11.5, weight: .semibold))
        .padding(.horizontal, z(12)).frame(height: z(26))
        .foregroundStyle(primary ? Color.white : Color.primary)
        .background(Capsule().fill(primary ? Color.accentColor : Color.primary.opacity(0.1)))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(off).opacity(off ? 0.45 : 1)
  }
}

/// What a thread can do: answer it, resolve it.
struct ThreadAct {
  let store: PRStore
  let id: Int
}

/// The answer box and the Resolve button under a thread.
struct ThreadFoot: View {
  @ObservedObject var rv = Reviewing.shared
  let act: ThreadAct
  let thread: PRDetail.Thread
  @StateObject private var text = Box("")
  @StateObject private var open = Box(false)

  var body: some View {
    let busy = rv.busy.contains(thread.id)
    VStack(alignment: .leading, spacing: z(6)) {
      if open.v {
        TextEditor(text: $text.v).font(.system(size: Zoom.s * 12.5)).scrollContentBackground(.hidden)
          .frame(minHeight: z(44), maxHeight: z(140)).padding(z(5))
          .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
      }
      HStack(spacing: z(8)) {
        if open.v {
          Button("Cancel") { open.v = false; text.v = "" }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
          Spacer()
          let words = text.v.trimmingCharacters(in: .whitespacesAndNewlines)
          Button {
            Task { if await rv.reply(act.store, act.id, thread: thread.id, words) { text.v = ""; open.v = false } }
          } label: {
            Text(busy ? "Sending" : "Reply").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.white)
              .padding(.horizontal, z(12)).frame(height: z(24)).background(Capsule().fill(Color.accentColor))
          }
          .buttonStyle(.plain).disabled(words.isEmpty || busy).opacity(words.isEmpty ? 0.45 : 1)
          .keyboardShortcut(.return, modifiers: .command)
        } else {
          Button { open.v = true } label: {
            Text("Reply").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, z(9)).frame(height: z(26))
              .background(RoundedRectangle(cornerRadius: z(7)).fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          Button {
            Task { await rv.resolve(act.store, act.id, thread: thread.id, !thread.resolved) }
          } label: {
            Text(thread.resolved ? "Unresolve" : "Resolve").font(.system(size: Zoom.s * 11.5, weight: .semibold))
              .padding(.horizontal, z(11)).frame(height: z(26)).foregroundStyle(.primary)
              .background(Capsule().fill(Color.primary.opacity(0.09)))
          }
          .buttonStyle(.plain).disabled(busy)
        }
      }
      .font(.system(size: Zoom.s * 11.5, weight: .medium))
    }
  }
}

// MARK: - The review bar

/// Compact floating review trigger (bottom-right) and opaque elevated composer card.
/// Keeps the bottom of PR content completely unobstructed when collapsed, with zero text bleed-through.
struct ReviewBar: View {
  @ObservedObject var rv: Reviewing
  @ObservedObject var store: PRStore
  let id: Int
  let d: PRDetail
  let mine: Bool

  var body: some View {
    let drafts = rv.drafts[id]?.count ?? 0
    let open = rv.finishing == id
    if open {
      VStack(alignment: .trailing, spacing: z(10)) {
        FinishReview(rv: rv, store: store, id: id, mine: mine, drafts: drafts)
        HStack(spacing: z(8)) {
          if drafts > 0 {
            HStack(spacing: z(5)) {
              Circle().fill(Ask.back.color).frame(width: z(6), height: z(6))
              Text(drafts == 1 ? "1 draft comment" : "\(drafts) draft comments").font(.system(size: Zoom.s * 11.5, weight: .medium))
            }
            .foregroundStyle(.secondary)
          }
          Spacer(minLength: z(4))
          triggerButton(drafts: drafts, open: true)
        }
      }
      .padding(.horizontal, z(14)).padding(.vertical, z(12))
      .frame(maxWidth: z(540))
      .background(RoundedRectangle(cornerRadius: z(16), style: .continuous).fill(Tone.sheet))
      .overlay(RoundedRectangle(cornerRadius: z(16), style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
    } else if drafts > 0 {
      HStack(spacing: z(10)) {
        HStack(spacing: z(5)) {
          Circle().fill(Ask.back.color).frame(width: z(6), height: z(6))
          Text(drafts == 1 ? "1 comment waits" : "\(drafts) comments wait").font(.system(size: Zoom.s * 11.5, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.leading, z(6))
        triggerButton(drafts: drafts, open: false)
      }
      .padding(z(4))
      .background(Capsule().fill(Tone.sheet))
      .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
    } else {
      triggerButton(drafts: 0, open: false)
    }
  }

  private func triggerButton(drafts: Int, open: Bool) -> some View {
    Button { withAnimation(.snappy(duration: 0.22)) { rv.finishing = open ? nil : id } } label: {
      HStack(spacing: z(5)) {
        Text(mine ? (drafts > 0 ? "Send comments" : "Comment") : (drafts > 0 ? "Finish review" : "Review"))
          .font(.system(size: Zoom.s * 12, weight: .semibold))
        if drafts > 0 {
          Text("\(drafts)").font(.system(size: Zoom.s * 10.5, weight: .bold).monospacedDigit())
            .padding(.horizontal, z(5)).frame(height: z(16)).background(Capsule().fill(.white.opacity(0.25)))
        }
        Image(systemName: "chevron.up").font(.system(size: Zoom.s * 9, weight: .bold)).rotationEffect(.degrees(open ? 180 : 0))
      }
      .padding(.horizontal, z(14)).frame(height: z(30)).foregroundStyle(.white)
      .background(Capsule().fill(Status.approved.color))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain).help("Write the review and send it (r)")
  }
}

/// The review itself: a few words, the verdict, and send.
struct FinishReview: View {
  @ObservedObject var rv: Reviewing
  let store: PRStore
  let id: Int
  let mine: Bool
  let drafts: Int
  @StateObject private var text: Box<String>
  @StateObject private var verdict = Box("COMMENT")
  @FocusState private var focused: Bool

  init(rv: Reviewing, store: PRStore, id: Int, mine: Bool, drafts: Int) {
    self.rv = rv; self.store = store; self.id = id; self.mine = mine; self.drafts = drafts
    _text = StateObject(wrappedValue: Box(rv.summary[id] ?? ""))
  }

  private let choices: [(String, String, String, Color)] = [
    ("COMMENT", "Comment", "bubble.left", Color.accentColor),
    ("APPROVE", "Approve", "checkmark", Status.approved.color),
    ("REQUEST_CHANGES", "Request changes", "arrow.uturn.backward", Status.blocked.color),
  ]

  var body: some View {
    let words = text.v.trimmingCharacters(in: .whitespacesAndNewlines)
    // GitHub needs words or a comment for anything but the yes.
    let off = rv.sending.contains(id) || (verdict.v != "APPROVE" && words.isEmpty && drafts == 0)
    let pick = choices.first { $0.0 == verdict.v } ?? choices[0]
    VStack(alignment: .leading, spacing: z(10)) {
      TextEditor(text: $text.v).font(.system(size: Zoom.s * 13)).scrollContentBackground(.hidden)
        .focused($focused)
        .frame(height: z(72)).padding(z(6))
        .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
        .overlay(alignment: .topLeading) {
          if text.v.isEmpty { Text(mine ? "Leave a comment" : "Leave a summary, or just pick a verdict").font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).padding(.horizontal, z(11)).padding(.vertical, z(6)).allowsHitTesting(false) }
        }
        .onChange(of: text.v) { _, v in rv.summary[id] = v }
      HStack(spacing: z(6)) {
        if !mine {
          ForEach(choices, id: \.0) { c in
            let on = verdict.v == c.0
            Button { verdict.v = c.0 } label: {
              HStack(spacing: z(5)) {
                Image(systemName: c.2).font(.system(size: Zoom.s * 10, weight: .bold))
                Text(c.1).font(.system(size: Zoom.s * 11.5, weight: .semibold))
              }
              .padding(.horizontal, z(11)).frame(height: z(26))
              .foregroundStyle(on ? c.3 : Color.secondary)
              .background(Capsule().fill(on ? c.3.opacity(0.16) : Color.primary.opacity(0.05)))
              .overlay(Capsule().strokeBorder(on ? c.3.opacity(0.5) : .clear, lineWidth: 1))
              .contentShape(Capsule())
            }
            .buttonStyle(.plain)
          }
        }
        Spacer(minLength: z(4))
        if drafts > 0 {
          Button("Discard") { rv.drafts[id] = nil; rv.finishing = nil }.buttonStyle(.plain)
            .font(.system(size: Zoom.s * 11.5, weight: .medium)).foregroundStyle(.secondary).help("Delete the \(drafts) comments that wait")
        }
        Button {
          Task { _ = await rv.submit(store, id, event: mine ? "COMMENT" : verdict.v, text: words) }
        } label: {
          Text(rv.sending.contains(id) ? "Sending" : (mine || verdict.v == "COMMENT" ? "Send" : pick.1))
            .font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, z(14)).frame(height: z(28))
            .background(Capsule().fill(mine ? Color.accentColor : pick.3))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(off).opacity(off ? 0.45 : 1)
        .keyboardShortcut(.return, modifiers: .command)
        .help("Send the review (⌘↩)")
      }
    }
    .onAppear { DispatchQueue.main.async { focused = true } }
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }
}

// MARK: - Reviewers

/// The people on a pull request's review, each with what they said last.
struct ReviewersRow: View {
  let reviewers: [PRDetail.Reviewer]

  var body: some View {
    HStack(spacing: z(10)) {
      ForEach(reviewers) { r in
        let (icon, color): (String, Color) = r.state == "APPROVED" ? ("checkmark", Status.approved.color)
          : r.state == "CHANGES_REQUESTED" ? ("arrow.uturn.backward", Status.blocked.color)
          : r.state == "REQUESTED" ? ("clock", Color.secondary) : ("bubble.left", Color.secondary)
        HStack(spacing: z(5)) {
          Face(login: r.login, url: r.avatar, size: 18)
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: icon).font(.system(size: Zoom.s * 6.5, weight: .heavy)).foregroundStyle(.white)
                .frame(width: z(11), height: z(11)).background(Circle().fill(r.state == "REQUESTED" || r.state == "COMMENTED" ? Color.gray : color))
                .offset(x: z(3), y: z(3))
            }
          Text(r.login).font(.system(size: Zoom.s * 11.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        }
        .help(r.login + ": " + (["APPROVED": "approved", "CHANGES_REQUESTED": "asked for changes", "REQUESTED": "asked to review, not yet", "COMMENTED": "commented", "DISMISSED": "dismissed"][r.state] ?? r.state.lowercased()))
      }
    }
  }
}

// MARK: - The review list, by person

/// Above the list of pull requests to review: one chip for each author, to see only theirs.
struct PeopleStrip: View {
  let nav: Nav
  @ObservedObject private var listNav: ListNav
  let asks: [PR]
  var small = false
  var team = false  // the team's list: each chip counts all of that person's pull requests

  init(nav: Nav, asks: [PR], small: Bool = false, team: Bool = false) {
    self.nav = nav; self._listNav = ObservedObject(wrappedValue: nav.list)
    self.asks = asks; self.small = small; self.team = team
  }

  private func count(_ prs: [PR]) -> Int { team ? prs.count : prs.filter { $0.ask?.yours == true }.count }

  var body: some View {
    let authors = Dictionary(grouping: asks, by: \.author).map { (login: $0.key, prs: $0.value) }
      .sorted { a, b in
        let x = count(a.prs), y = count(b.prs)
        return x != y ? x > y : a.login < b.login
      }
    if authors.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: z(4)) {
          chip(nil, "Everyone", count(asks), avatar: "")
          ForEach(authors, id: \.login) { a in
            chip(a.login, a.login, count(a.prs), avatar: a.prs.first?.avatar ?? "")
          }
        }
        .padding(.horizontal, z(small ? 8 : 4))
      }
    }
  }

  private func chip(_ login: String?, _ title: String, _ count: Int, avatar: String) -> some View {
    let on = listNav.person == login
    return Button { Feel.play(.step); withAnimation(.snappy(duration: 0.2)) { listNav.person = on ? nil : login } } label: {
      HStack(spacing: z(5)) {
        if let login { Face(login: login, url: avatar, size: small ? 14 : 16) }
        Text(title).font(.system(size: Zoom.s * (small ? 11 : 12), weight: .medium)).foregroundStyle(on ? Color.primary : Color.secondary)
        if count > 0 { Text("\(count)").font(.system(size: Zoom.s * (small ? 10 : 11), weight: .semibold).monospacedDigit()).foregroundStyle(team ? Color.secondary : Ask.new.color) }
      }
      .padding(.leading, z(login == nil ? 10 : 4)).padding(.trailing, z(10)).frame(height: z(small ? 22 : 26))
      .background(Capsule().fill(Color.primary.opacity(on ? 0.13 : 0.05)))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help(login.map { "Only the pull requests \($0) wrote" } ?? "Everyone's pull requests")
  }
}

// MARK: - Window and keys

/// The window a view is in, for keys that belong to that window only.
final class WindowRef { weak var window: NSWindow? }

struct WindowReader: NSViewRepresentable {
  let ref: WindowRef
  func makeNSView(context: Context) -> NSView { let v = Probe(); v.ref = ref; return v }
  func updateNSView(_ v: NSView, context: Context) {}
  private final class Probe: NSView {
    var ref: WindowRef?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); ref?.window = window }
  }
}

/// True while the person types into a text box, so a letter is a letter and not a key command.
@MainActor func typing(_ w: NSWindow?) -> Bool {
  guard let r = w?.firstResponder else { return false }
  if let t = r as? NSTextView { return t.isEditable }
  return r is NSTextField
}

// MARK: - Pictures

extension PRStore {
  /// The pictures' pull request to review: someone else's, a few files, one thread open on a line, a comment
  /// waiting, a file already viewed.
  func dressDemoReview(_ d: inout PRDetail, _ pr: PR?) {
    guard let pr, pr.ask != nil else { return }
    d.author = pr.author
    d.headOid = "c3d4e5f6a7"
    d.myLastOid = pr.ask == .back ? "b2c3d4e5f6" : nil
    d.myLastAt = pr.rounds.last?.at
    d.diff = (d.diff ?? "") + "\n" + """
    diff --git a/web/src/billing/InvoiceRow.tsx b/web/src/billing/InvoiceRow.tsx
    index 3c4d5e6..7f8a9b0 100644
    --- a/web/src/billing/InvoiceRow.tsx
    +++ b/web/src/billing/InvoiceRow.tsx
    @@ -1,14 +1,22 @@
     import { formatMoney } from "../money";
    +import { downloadPdf } from "./pdf";

     export function InvoiceRow({ invoice }: { invoice: Invoice }) {
    -  const total = invoice.lines.reduce((a, l) => a + l.amount, 0);
    +  // Totals come from the server now, so rounding matches the PDF.
    +  const total = invoice.total;
       return (
         <tr>
           <td>{invoice.number}</td>
           <td>{formatMoney(total, invoice.currency)}</td>
    +      <td>
    +        <button onClick={() => downloadPdf(invoice.id)}>Download</button>
    +      </td>
         </tr>
       );
     }
    diff --git a/web/src/billing/pdf.ts b/web/src/billing/pdf.ts
    new file mode 100644
    --- /dev/null
    +++ b/web/src/billing/pdf.ts
    @@ -0,0 +1,9 @@
    +export async function downloadPdf(id: string) {
    +  const res = await fetch(`/api/invoices/${id}/pdf`);
    +  if (!res.ok) throw new Error("PDF failed: " + res.status);
    +  const blob = await res.blob();
    +  const url = URL.createObjectURL(blob);
    +  window.open(url, "_blank");
    +  setTimeout(() => URL.revokeObjectURL(url), 60_000);
    +}
    +
    """
    d.changedFiles = 4
    d.viewed = ["Tests/SyncTests/QueueTests.swift": "VIEWED", "web/src/billing/pdf.ts": "UNVIEWED", "Sources/Sync/Queue.swift": pr.ask == .back ? "DISMISSED" : "UNVIEWED"]
    let now = Date()
    d.reviewers = [.init(login: "you", avatar: "", state: pr.ask == .back ? "CHANGES_REQUESTED" : "REQUESTED"),
                   .init(login: "sam", avatar: "", state: "APPROVED"), .init(login: "review-agent", avatar: "", state: "COMMENTED")]
    let thread = PRDetail.Thread(id: "tt1", path: "web/src/billing/InvoiceRow.tsx", line: 7, resolved: false, outdated: false,
                                 hunk: "@@ -1,14 +1,22 @@\n+  // Totals come from the server now, so rounding matches the PDF.\n+  const total = invoice.total;",
                                 notes: [.init(id: "tn1", author: "sam", body: "Is `invoice.total` already in the smallest unit, like the lines were?", at: now.addingTimeInterval(-7200)),
                                         .init(id: "tn2", author: pr.author, body: "Yes, cents. Same as before.", at: now.addingTimeInterval(-5000))],
                                 side: "RIGHT", start: nil)
    d.events.append(.init(id: "rv1", review: true, author: "sam", state: "COMMENTED", body: "", at: now.addingTimeInterval(-7200), key: "rv1", threads: [thread]))
    d.events.sort { $0.at < $1.at }
    if Reviewing.shared.drafts[pr.id] == nil {
      Reviewing.shared.drafts[pr.id] = [Draft(path: "web/src/billing/pdf.ts", line: 6, side: "RIGHT", body: "Opening a new tab gets blocked in Safari after an await. A link with `download` works everywhere:\n\n```suggestion\n  const a = Object.assign(document.createElement(\"a\"), { href: url, download: `invoice-${id}.pdf` });\n  a.click();\n```")]
    }
  }
}
