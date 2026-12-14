import AppKit
import SwiftUI

// MARK: - The review guide

/// What a reviewer needs from a pull request before the first line of it: the few places where a person has to read
/// and think, what to skim, and what is safe to skip. A large pull request written by an agent is mostly not worth
/// reading line by line, and the reviewer cannot tell which part is.
///
/// Two layers. The software does what needs no judgment and must never be wrong: it sorts every file by what it is
/// (code, test, generated, deleted), finds the same edit made in many files, and accounts for every file, so nothing
/// is hidden. The AI does the one thing that needs judgment: of the code that is left, which places decide whether
/// the change is right, and what to ask of each. Every place it names is checked against the real diff.
/// With no AI the guide still stands, on the first layer alone.
struct Guide: Codable, Equatable {
  /// One place to read: lines of one file, and the question to answer there.
  struct Spot: Codable, Equatable, Identifiable {
    var path: String
    var lo: Int
    var hi: Int
    var title: String
    /// What this place does now, in plain words, for someone who has not seen the code.
    var what = ""
    var check: String
    var id: String { "\(path):\(lo)" }
  }

  /// Files that go together, named by what they do for the change.
  struct Group: Codable, Equatable, Identifiable {
    var title: String
    var paths: [String]
    var note = ""
    var id: String { title + "|" + (paths.first ?? "") }
  }

  var gist = ""
  var read: [Spot] = []
  var skim: [Group] = []
  var skip: [Group] = []
  var risks: [String] = []
  var byAI = false
  /// Small enough to read whole: the guide then only says so.
  var small = false
  var readLines = 0
  var skipLines = 0
  var total = 0
  var files = 0

  var skimFiles: Int { skim.reduce(0) { $0 + $1.paths.count } }
  var skipFiles: Int { skip.reduce(0) { $0 + $1.paths.count } }
  var skipPaths: Set<String> { Set(skip.flatMap(\.paths)) }

  // MARK: What a file is

  enum Kind { case code, config, test, docs, copy, generated, asset }

  static func kind(_ f: DiffFile) -> Kind {
    let p = "/" + f.path.lowercased(), file = (p as NSString).lastPathComponent, ext = (p as NSString).pathExtension
    if f.note == "Binary file" || ["png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "pdf", "woff", "woff2", "ttf", "otf", "mp4", "mov", "mp3", "wav", "icns", "zip"].contains(ext) { return .asset }
    if file.hasSuffix(".lock") || file.hasSuffix("lock.yaml") || file.hasSuffix("lock.yml") || file.hasSuffix("lock.json") || file == "package.resolved"
      || ext == "snap" || ext == "map" || file.contains(".min.") || file.contains(".generated.") || file.contains("_generated.") || file.hasSuffix(".pb.go") || file.hasSuffix(".g.dart")
      || ["/dist/", "/build/", "/vendor/", "/node_modules/", "/__generated__/", "/generated/", "/__snapshots__/", "/pods/"].contains(where: { p.contains($0) }) { return .generated }
    if Proof.isTest(f.path) { return .test }
    if ["md", "mdx", "txt", "rst", "adoc"].contains(ext) { return .docs }
    if p.contains("/locales/") || p.contains("/locale/") || p.contains("/i18n/") || ext == "strings" || ext == "xcstrings" || ext == "po" { return .copy }
    if ["json", "yaml", "yml", "toml", "ini", "env", "plist", "xml", "cfg", "conf", "gradle", "properties"].contains(ext) || file.hasPrefix(".") { return .config }
    return .code
  }

  /// The first and the last changed line of a file, as numbered in the new file.
  private static func span(_ f: DiffFile) -> (lo: Int, hi: Int) {
    let added = f.lines.filter { $0.kind == 1 }.map(\.new)
    if let lo = added.first, let hi = added.last { return (lo, hi) }
    let near = f.lines.filter { $0.kind == 0 }.map(\.new)
    return (near.first ?? 1, near.first ?? 1)
  }

  private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

  // MARK: The first layer: no AI

  /// Everything the diff alone says. Every file lands in exactly one place.
  static func plain(_ files: [DiffFile]) -> Guide {
    var g = Guide()
    g.files = files.count
    g.total = files.reduce(0) { $0 + $1.adds + $1.dels }
    var kinds: [String: Kind] = [:]
    for f in files { kinds[f.path] = kind(f) }

    // The same small edit made in many files: read one of them, not all.
    var same: [String: [DiffFile]] = [:]
    for f in files where kinds[f.path] == .code && f.note.isEmpty && f.adds + f.dels > 0 && f.adds + f.dels <= 6 {
      let key = Set(f.lines.filter { $0.kind == 1 }.map { $0.text.trimmingCharacters(in: .whitespaces) }).sorted().joined(separator: "\n")
      if !key.isEmpty { same[key, default: []].append(f) }
    }
    var taken: Set<String> = []
    for (key, group) in same.sorted(by: { $0.value.count > $1.value.count }) where group.count >= 3 {
      let line = key.split(separator: "\n").first.map(String.init) ?? ""
      g.skip.append(Group(title: "The same edit in \(group.count) files", paths: group.map(\.path), note: "Read one: " + String(line.prefix(90))))
      taken.formUnion(group.map(\.path))
    }
    func of(_ k: Kind) -> [DiffFile] { files.filter { kinds[$0.path] == k && !taken.contains($0.path) } }

    let renamed = files.filter { $0.note.hasPrefix("Renamed") && $0.adds + $0.dels == 0 && !taken.contains($0.path) }
    if !renamed.isEmpty { g.skip.append(Group(title: renamed.count == 1 ? "A file renamed, nothing changed in it" : "\(renamed.count) files renamed, nothing changed in them", paths: renamed.map(\.path))); taken.formUnion(renamed.map(\.path)) }
    let made = of(.generated)
    if !made.isEmpty { g.skip.append(Group(title: "Written by a machine", paths: made.map(\.path), note: "Lock files, snapshots and built output")) }
    let assets = of(.asset)
    if !assets.isEmpty { g.skip.append(Group(title: "Images and other files without lines", paths: assets.map(\.path))) }
    taken.formUnion(made.map(\.path)); taken.formUnion(assets.map(\.path))

    let gone = files.filter { $0.note == "Deleted" && !taken.contains($0.path) }
    if !gone.isEmpty { g.skim.append(Group(title: gone.count == 1 ? "A file deleted" : "\(gone.count) files deleted", paths: gone.map(\.path), note: "Check that nothing still needs them")); taken.formUnion(gone.map(\.path)) }

    let core = of(.code).sorted { $0.adds + $0.dels > $1.adds + $1.dels }
    let coreLines = core.reduce(0) { $0 + $1.adds + $1.dels }
    g.small = coreLines <= 60 && core.count <= 4 && g.total <= 400
    let first = g.small ? core : Array(core.prefix(5))
    for f in first {
      let s = span(f)
      g.read.append(Spot(path: f.path, lo: s.lo, hi: s.hi, title: name(f.path), check: f.note == "New file" ? "New file" : ""))
    }
    let rest = core.dropFirst(first.count)
    if !rest.isEmpty { g.skim.append(Group(title: "Other code", paths: rest.map(\.path))) }
    let config = of(.config), tests = of(.test), copy = of(.copy), docs = of(.docs)
    if !config.isEmpty { g.skim.append(Group(title: "Settings", paths: config.map(\.path))) }
    if !tests.isEmpty { g.skim.append(Group(title: "Tests", paths: tests.map(\.path), note: "Do they test what the change claims?")) }
    if !copy.isEmpty { g.skim.append(Group(title: "Words and translations", paths: copy.map(\.path))) }
    if !docs.isEmpty { g.skim.append(Group(title: "Docs", paths: docs.map(\.path))) }
    g.count(files)
    return g
  }

  private mutating func count(_ files: [DiffFile]) {
    let by = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    let skipped = skipPaths
    skipLines = skipped.reduce(0) { $0 + (by[$1].map { $0.adds + $0.dels } ?? 0) }
    readLines = read.reduce(0) { n, s in
      guard let f = by[s.path] else { return n }
      let inside = f.lines.filter { $0.kind == 1 && $0.new >= s.lo && $0.new <= s.hi }.count
      return n + max(inside, 1)
    }
  }

  // MARK: The second layer: what the AI saw, checked against the diff

  /// Puts the AI's answer on top of the first layer. A path that is not in the diff is dropped, and so is a file the
  /// first layer already set aside. Lines are moved onto the nearest change. A file the AI did not mention is kept,
  /// under "Also changed".
  static func merged(_ base: Guide, _ j: [String: Any], _ files: [DiffFile]) -> Guide {
    var g = base
    let by = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    let set = base.skipPaths
    func may(_ p: String) -> Bool {
      guard let f = by[p], !set.contains(p), f.note != "Deleted" else { return false }
      let k = kind(f)
      return k == .code || k == .config
    }
    func text(_ v: Any?, _ max: Int) -> String { String(((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(max)) }
    func int(_ v: Any) -> Int? { (v as? Int) ?? (v as? Double).map(Int.init) ?? Int(v as? String ?? "") }

    var read: [Spot] = []
    for o in (j["read"] as? [[String: Any]] ?? []).prefix(7) {
      let path = text(o["path"], 400)
      guard may(path), let f = by[path] else { continue }
      let changed = f.lines.filter { $0.kind == 1 }.map(\.new)
      let nums = (o["lines"] as? [Any] ?? []).compactMap(int)
      var lo = nums.first ?? changed.first ?? 1, hi = nums.last ?? lo
      if hi < lo { swap(&lo, &hi) }
      hi = min(hi, lo + 120)
      // On a change, or it is moved to the nearest one: a place nobody changed is not a place to review.
      if !changed.isEmpty, !changed.contains(where: { $0 >= lo - 2 && $0 <= hi + 2 }) {
        let near = changed.min { abs($0 - lo) < abs($1 - lo) } ?? lo
        lo = near; hi = near
      }
      if read.contains(where: { $0.path == path && $0.lo <= hi && lo <= $0.hi }) { continue }
      let title = text(o["title"], 60)
      read.append(Spot(path: path, lo: lo, hi: hi, title: title.isEmpty ? name(path) : title, what: text(o["what"], 260), check: text(o["check"], 200)))
    }
    guard !read.isEmpty else { return base }
    g.read = read

    let inRead = Set(read.map(\.path))
    var placed = inRead
    var skim: [Group] = []
    for o in j["skim"] as? [[String: Any]] ?? [] {
      let paths = (o["paths"] as? [String] ?? []).filter { may($0) && !placed.contains($0) }
      guard !paths.isEmpty else { continue }
      placed.formUnion(paths)
      let title = text(o["title"], 60)
      skim.append(Group(title: title.isEmpty ? "Other changes" : title, paths: paths))
    }
    // What the first layer had as code to read or skim and the AI left out is still shown.
    let left = files.map(\.path).filter { may($0) && !placed.contains($0) }
    if !left.isEmpty { skim.append(Group(title: skim.isEmpty ? "The rest of the code" : "Also changed", paths: left)) }
    let fixed = base.skim.filter { $0.title != "Other code" && $0.title != "Settings" }
    g.skim = skim + fixed

    g.gist = text(j["gist"], 240)
    let noise = ["cut off", "cut short", "truncat", "not shown", "could not be checked"]
    g.risks = (j["risks"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { r in !r.isEmpty && !noise.contains { r.lowercased().contains($0) } }.prefix(3).map { String($0.prefix(220)) }
    g.byAI = true
    g.count(files)
    return g
  }

  // MARK: What the AI is given

  /// Short on purpose: it runs on a small model for every pull request you open.
  static let voice = """
  You prepare a code reviewer for a pull request. The reviewer is short on time and the change may be large and \
  written by an AI agent. Tell them the few places where a human must read the code and think, so they can skim or \
  skip the rest safely.
  You get the title, the description, the list of changed files, and the changed lines with their line numbers in \
  the new file. The changed lines may be cut short to save space. Never mention that.
  Answer with JSON only:
  {"gist":"...","read":[{"path":"...","lines":[first,last],"title":"...","what":"...","check":"..."}],"skim":[{"title":"...","paths":["..."]}],"risks":["..."]}
  - gist: one plain sentence, at most 16 words: what this change does for the product or the system. Not how.
  - read: the places that decide whether this change is right or wrong: the core new logic, a changed condition, a \
  security or money or data rule, an edge case, a changed contract others rely on. One entry is one place: a path \
  from the list, copied exactly, and the first and last line numbers of that place as given in the changed lines. \
  Order them the way to read them: the heart of the change first, then what depends on it. As few as honestly cover \
  it: 1 or 2 for a small change, up to 7 for a very large one. Never list a test, a doc, a generated file, or an \
  import-only edit here.
    title: 2 to 4 words naming the place. what: ONE short plain sentence, at most 14 words, saying what this \
  code does now, to someone who has never seen this codebase. No file names, no jargon you can avoid. \
  check: the one question to answer by reading it, concrete to this code, at most 12 words. Not "is it correct?".
  - skim: every other code or config file, in groups by what it does for the change, each with a title of 2 to 6 \
  words ("Call sites updated", "New settings wired in"). Paths copied exactly. Leave tests and docs out.
  - risks: at most 2 sentences of at most 14 words each, only for something real you saw in the lines: a missing check, an unhandled \
  case, behaviour changed without a test. Leave it empty when you saw none. Never invent one.
  Plain words. No praise, no filler.
  """

  /// The pull request, cut down to what the question needs: every file by name, the same edits once, and the
  /// changed lines of the code, the largest files first, inside a budget.
  static func digest(title: String, body: String, files: [DiffFile], base: Guide, budget: Int = 26_000) -> String {
    let set = base.skipPaths
    var out = ["PULL REQUEST: " + title,
               "DESCRIPTION: " + String(body.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(1200)), "",
               "FILES (path | what | +added -removed):"]
    let listed = files.filter { !set.contains($0.path) }.sorted { $0.adds + $0.dels > $1.adds + $1.dels }
    for f in listed.prefix(120) {
      let k = kind(f)
      let what = f.note == "Deleted" ? "deleted" : (f.note == "New file" ? "new " : "") + (k == .test ? "test" : k == .docs ? "docs" : k == .copy ? "copy" : k == .config ? "config" : "code")
      out.append("\(f.path) | \(what) | +\(f.adds) -\(f.dels)")
    }
    if listed.count > 120 { out.append("... and \(listed.count - 120) more small files") }
    for s in base.skip { out.append("SET ASIDE: \(s.title)" + (s.note.isEmpty ? "" : " (\(s.note))")) }
    out.append(""); out.append("CHANGED LINES (the number is the line in the new file):")
    var used = 0
    let code = listed.filter { let k = kind($0); return (k == .code || k == .config) && $0.note != "Deleted" }
    let tests = listed.filter { kind($0) == .test && $0.note != "Deleted" }
    for f in code + tests {
      guard used < budget else { break }
      let cap = min(kind(f) == .test ? 700 : 3200, budget - used)
      var text = "", new = 0
      for l in f.lines {
        if text.count >= cap { break }
        switch l.kind {
        case 1: new = l.new; text += "\(l.new)+ \(l.text.prefix(160))\n"
        case 2: text += "\(new + 1)- \(l.text.prefix(160))\n"
        case 3: text += "...\n"
        default: new = l.new
        }
      }
      text = String(text.prefix(cap))
      out.append("=== \(f.path)\n" + text)
      used += text.count
    }
    return out.joined(separator: "\n")
  }

  /// A large pull request's guide, for pictures.
  static let sample: Guide = {
    var g = Guide()
    g.gist = "Stops links left by an agent from reaching files outside the data folder."
    g.read = [
      Spot(path: "Sources/Sync/Queue.swift", lo: 12, hi: 40, title: "Link judgment rules", what: "Every link in the data folder is judged before it is followed.", check: "Is every link that leads outside refused?"),
      Spot(path: "Sources/Sync/Queue.swift", lo: 53, hi: 75, title: "Data root held open", what: "The data folder is opened once and kept open.", check: "Can a replaced data folder make this reopen a stale root?"),
      Spot(path: "Sources/Storage/LinkGuard.swift", lo: 36, hi: 62, title: "Read and write holds", what: "Reads and writes hold the file first, then let go.", check: "Is the handle always closed before it throws?"),
      Spot(path: "Sources/Storage/DataFS.swift", lo: 56, hi: 80, title: "Guarded entry points", what: "The file functions everything else calls now go through the guard.", check: "Can any call still skip the guard on the cloud?"),
    ]
    g.risks = ["If the native module is missing, every file operation throws."]
    g.skim = [Group(title: "Callers switched to the guard", paths: (1...7).map { "Sources/Routes/R\($0).swift" }),
              Group(title: "Lint rule that enforces it", paths: ["tools/lint/a.mjs", "tools/lint/b.mjs", ".lintrc.json"]),
              Group(title: "Tests", paths: (1...9).map { "Tests/T\($0).swift" }, note: "Do they test what the change claims?")]
    g.skip = [Group(title: "The same edit in 121 files", paths: (1...121).map { "Sources/Routes/api/f\($0).ts" }, note: "Read one: import fs from \"@/lib/storage/data-fs\"")]
    g.byAI = true; g.readLines = 172; g.skipLines = 242; g.total = 5209; g.files = 248
    return g
  }()

  // MARK: As words, for the pull request itself

  /// The guide as Markdown, for an author to put in the description or a comment.
  var markdown: String {
    var out: [String] = ["### Review guide"]
    if !gist.isEmpty { out.append(gist) }
    if small { out.append("Small change: \(total) lines. Read it whole.") }
    else {
      out.append(""); out.append("**Read these \(read.count == 1 ? "place" : "\(read.count) places")** (\(readLines) of \(total) lines)")
      for (i, s) in read.enumerated() {
        out.append("\(i + 1). **\(s.title)**: `\(s.path):\(s.lo)" + (s.hi > s.lo ? "-\(s.hi)`" : "`") + (s.what.isEmpty ? "" : " " + s.what) + (s.check.isEmpty ? "" : " *Check:* " + s.check))
      }
    }
    if !risks.isEmpty { out.append(""); out.append("**Look out for**"); out += risks.map { "- " + $0 } }
    if !skim.isEmpty { out.append(""); out.append("**Skim**"); out += skim.map { "- \($0.title): \($0.paths.count == 1 ? "`\($0.paths[0])`" : "\($0.paths.count) files")" } }
    if !skip.isEmpty { out.append(""); out.append("**Safe to skip**"); out += skip.map { "- \($0.title)" + ($0.paths.count == 1 ? ": `\($0.paths[0])`" : "") } }
    return out.joined(separator: "\n")
  }
}

// MARK: - Keeping the guides

/// One guide for each commit of a pull request. The first layer shows at once; the AI's reading replaces it when it
/// comes, and is kept on disk, so a pull request is read once for each commit, not each time it is opened.
@MainActor
final class GuideStore: ObservableObject {
  static let shared = GuideStore()
  @Published private(set) var guides: [String: Guide] = [:]
  @Published private(set) var thinking: Set<String> = []
  /// The places already opened, by guide: they are ticked, and "Next" goes to the first one that is not.
  @Published private(set) var seen: [String: Set<String>] = [:]
  func saw(_ id: Int, _ sha: String, _ s: Guide.Spot) { seen[Self.key(id, sha), default: []].insert(s.id) }
  func seen(_ id: Int, _ sha: String) -> Set<String> { seen[Self.key(id, sha)] ?? [] }
  private var asked: Set<String> = []
  private var skips: [String: Set<String>] = [:]

  static var isOn: Bool { UserDefaults.standard.bool(forKey: "guide") }
  static func setOn(_ on: Bool) { UserDefaults.standard.set(on, forKey: "guide") }

  private static let dir: URL = {
    let u = Config.supportDir.appendingPathComponent("guides")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    // Guides of commits long gone are swept.
    let old = Date().addingTimeInterval(-30 * 86400)
    for f in (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
      if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old { try? FileManager.default.removeItem(at: f) }
    }
    return u
  }()

  static func key(_ id: Int, _ sha: String) -> String { "\(id)-\(sha.prefix(12))" }
  func guide(_ id: Int, _ sha: String) -> Guide? { Self.isOn ? guides[Self.key(id, sha)] : nil }
  func isThinking(_ id: Int, _ sha: String) -> Bool { thinking.contains(Self.key(id, sha)) }
  /// Files the guide set aside: they start folded.
  func skips(_ id: Int, _ sha: String, _ path: String) -> Bool { Self.isOn && skips[Self.key(id, sha)]?.contains(path) == true }

  private func set(_ key: String, _ g: Guide) {
    guides[key] = g
    skips[key] = g.skipPaths
  }

  /// Asked for when a pull request's page has its diff. Cheap to call again: each commit is read once.
  func want(id: Int, sha: String, title: String, body: String, files: [DiffFile]) {
    let key = Self.key(id, sha)
    guard Self.isOn, !sha.isEmpty, !files.isEmpty, !asked.contains(key) else { return }
    asked.insert(key)
    // `--guidedemo`: a full guide for pictures, with no AI asked.
    if CommandLine.arguments.contains("--guidedemo") { set(key, Guide.sample); return }
    let file = Self.dir.appendingPathComponent(key + "-v3.json")
    Task {
      let saved = await Task.detached { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Guide.self, from: $0) } }.value
      if let saved, saved.files == files.count { set(key, saved); return }
      let base = await Task.detached { Guide.plain(files) }.value
      set(key, base)
      // A small change needs no reading for you, and neither does one with no code to judge.
      guard !base.small, !base.read.isEmpty, let ai = Assistant.current, !CommandLine.arguments.contains("--demo") else { return }
      thinking.insert(key)
      defer { thinking.remove(key) }
      let data = await Task.detached { Guide.digest(title: title, body: body, files: files, base: base) }.value
      guard Self.isOn, Assistant.current == ai else { asked.remove(key); return }
      let j = await ai.ask(Guide.voice, data, timeout: 150)
      guard Self.isOn, Assistant.current == ai, let j else { asked.remove(key); return }
      let g = await Task.detached { Guide.merged(base, j, files) }.value
      set(key, g)
      if g.byAI, let d = try? JSONEncoder().encode(g) { try? d.write(to: file, options: .atomic) }
    }
  }

  /// For pictures and tests: a guide put in by hand.
  func put(_ id: Int, _ sha: String, _ g: Guide) { set(Self.key(id, sha), g) }
}

// MARK: - The card

/// The guide on a pull request's page: a short list to tick off, not a document. One line says what the change does
/// and how little of it there is to read. Each place to read is one line. Only the place you are on is open, with one
/// sentence on what it does and the one thing to check. Reading a place ticks it and opens the next.
struct GuideCard: View {
  let guide: Guide
  var thinking = false
  var mine = false
  var seen: Set<String> = []
  /// The pull request's own color, so the guide is a part of its page.
  var tint: Color = .accentColor
  /// The page's top already says what the change does; among the files the card says it.
  var gist = true
  let open: (Guide.Spot) -> Void
  let openFile: (String) -> Void
  @StateObject private var more = Box("")       // "skim", "skip", or nothing
  @StateObject private var folded = Box(Set<String>())
  @StateObject private var copied = Box(false)

  private var next: Guide.Spot? { guide.read.first { !seen.contains($0.id) } }
  private var done: Bool { !guide.read.isEmpty && next == nil }

  var body: some View {
    VStack(alignment: .leading, spacing: z(12)) {
      head
      VStack(alignment: .leading, spacing: z(2)) {
        ForEach(Array(guide.read.enumerated()), id: \.element.id) { i, s in step(i, s) }
      }
      .padding(.horizontal, z(-8))
      ForEach(guide.risks, id: \.self) { r in
        HStack(alignment: .firstTextBaseline, spacing: z(8)) {
          Image(systemName: "exclamationmark.triangle.fill").font(.system(size: Zoom.s * 10.5)).foregroundStyle(Status.waiting.color)
          Text(r).font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      foot
      if more.v == "skim" { groups(guide.skim) } else if more.v == "skip" { groups(guide.skip) }
    }
    .padding(z(16))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Color.primary.opacity(0.045)))
    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: seen)
    .accessibilityElement(children: .contain)
  }

  /// What it does, and the number that makes you want to start: how little of it there is to read.
  private var head: some View {
    let read = guide.small ? guide.total : guide.readLines
    return VStack(alignment: .leading, spacing: z(6)) {
      HStack(spacing: z(7)) {
        Image(systemName: done ? "checkmark.seal.fill" : "signpost.right.fill").font(.system(size: Zoom.s * 11.5, weight: .semibold))
          .foregroundStyle(done ? Status.approved.color : tint)
        Text(done ? "You read what matters" : guide.small ? "Small change" : mine ? "What your reviewer reads" : "Review guide")
          .font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary)
        if thinking { ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: z(14), height: z(14)) }
        Spacer(minLength: z(6))
        (Text("\(read.formatted())").foregroundStyle(.primary).fontWeight(.bold)
          + Text(guide.small ? (read == 1 ? " line" : " lines") : " of \(guide.total.formatted()) lines to read").foregroundStyle(.secondary))
          .font(.system(size: Zoom.s * 12).monospacedDigit()).lineLimit(1)
        Button {
          NSPasteboard.general.clearContents(); NSPasteboard.general.setString(guide.markdown, forType: .string)
          copied.v = true; Feel.play(.copied)
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied.v = false }
        } label: { Image(systemName: copied.v ? "checkmark" : "doc.on.doc").font(.system(size: Zoom.s * 11, weight: .medium)) }
        .buttonStyle(.plain).foregroundStyle(.tertiary).help("Copy the guide as Markdown, for the pull request's description")
      }
      if gist, !guide.gist.isEmpty {
        Text(guide.gist).font(.system(size: Zoom.s * 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// One place to read. A line when it waits or is done; open, with what it does and what to check, when it is next.
  private func step(_ i: Int, _ s: Guide.Spot) -> some View {
    let read = seen.contains(s.id), now = next?.id == s.id
    return Button { open(s) } label: {
      HStack(alignment: .top, spacing: z(11)) {
        ZStack {
          Circle().fill(read ? Status.approved.color : now ? tint : Color.primary.opacity(0.1))
          if read { Image(systemName: "checkmark").font(.system(size: Zoom.s * 10, weight: .heavy)).foregroundStyle(.white) }
          else { Text("\(i + 1)").font(.system(size: Zoom.s * 11.5, weight: .bold, design: .rounded)).foregroundStyle(now ? Color.white : Color.secondary) }
        }
        .frame(width: z(22), height: z(22))
        VStack(alignment: .leading, spacing: z(4)) {
          HStack(alignment: .firstTextBaseline, spacing: z(8)) {
            Text(s.title).font(.system(size: Zoom.s * 13.5, weight: now ? .semibold : .medium))
              .foregroundStyle(read ? .secondary : .primary).strikethrough(read, color: .secondary.opacity(0.5)).lineLimit(1)
            Spacer(minLength: z(6))
            Text((s.path as NSString).lastPathComponent).font(.system(size: Zoom.s * 11, design: .monospaced)).foregroundStyle(.tertiary)
              .lineLimit(1).truncationMode(.middle)
          }
          .frame(minHeight: z(22))
          if now {
            if !s.what.isEmpty {
              Text(s.what).font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            }
            if !s.check.isEmpty, s.check != "New file" {
              HStack(alignment: .firstTextBaseline, spacing: z(6)) {
                Image(systemName: "questionmark.circle.fill").font(.system(size: Zoom.s * 11)).foregroundStyle(tint)
                Text(s.check).font(.system(size: Zoom.s * 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                  .multilineTextAlignment(.leading)
              }
              .padding(.bottom, z(2))
            }
          }
        }
      }
      .padding(.vertical, z(5)).padding(.horizontal, z(8))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(now ? 0.05 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(GuideRowStyle())
    .help([s.what, s.check, s.path + ":\(s.lo)"].filter { !$0.isEmpty }.joined(separator: "\n"))
  }

  /// The one button that knows where you are, and what is left over: to skim and to skip.
  private var foot: some View {
    HStack(spacing: z(10)) {
      if let n = next {
        Button { open(n) } label: {
          HStack(spacing: z(6)) {
            Text(seen.isEmpty ? (guide.small ? "Read it" : "Start") : "Next").font(.system(size: Zoom.s * 13, weight: .bold))
            Image(systemName: "arrow.right").font(.system(size: Zoom.s * 10.5, weight: .heavy))
          }
          .foregroundStyle(.white).padding(.horizontal, z(14)).frame(height: z(30)).background(Capsule().fill(tint))
        }
        .buttonStyle(Press()).help("Opens the next place to read (g)")
      }
      if guide.read.count > 1 {
        HStack(spacing: z(4)) {
          ForEach(guide.read) { s in
            Capsule().fill(seen.contains(s.id) ? Status.approved.color : Color.primary.opacity(0.14)).frame(width: z(14), height: z(4))
          }
        }
        .accessibilityLabel("\(seen.count) of \(guide.read.count) read")
      }
      Spacer(minLength: z(6))
      if guide.skimFiles > 0 { rest("skim", "Skim \(guide.skimFiles.formatted())") }
      if guide.skipFiles > 0 { rest("skip", "Skip \(guide.skipFiles.formatted())") }
    }
  }

  private func rest(_ id: String, _ words: String) -> some View {
    Button { more.v = more.v == id ? "" : id; Feel.play(.step) } label: {
      HStack(spacing: z(4)) {
        Text(words).font(.system(size: Zoom.s * 12, weight: .medium).monospacedDigit())
        Image(systemName: "chevron.down").font(.system(size: Zoom.s * 8, weight: .bold)).rotationEffect(.degrees(more.v == id ? 180 : 0))
      }
      .foregroundStyle(more.v == id ? .primary : .secondary)
      .padding(.horizontal, z(9)).frame(height: z(24)).background(Capsule().fill(Color.primary.opacity(more.v == id ? 0.12 : 0.07)))
    }
    .buttonStyle(.plain)
    .help(id == "skim" ? "Files a look is enough for" : "Files with nothing to judge")
  }

  /// The files to skim or to skip, by group. A group opens to its files, and a file opens among the changes.
  private func groups(_ list: [Guide.Group]) -> some View {
    VStack(alignment: .leading, spacing: z(4)) {
      ForEach(list) { g in
        let shut = !folded.v.contains(g.id)
        Button { folded.v.formSymmetricDifference([g.id]) } label: {
          HStack(alignment: .firstTextBaseline, spacing: z(8)) {
            Image(systemName: "chevron.right").font(.system(size: Zoom.s * 8, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(shut ? 0 : 90))
            Text(g.title).font(.system(size: Zoom.s * 12.5, weight: .medium))
            Text("\(g.paths.count)").font(.system(size: Zoom.s * 11.5).monospacedDigit()).foregroundStyle(.tertiary)
            if !g.note.isEmpty { Text(g.note).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary).lineLimit(1) }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if !shut {
          ForEach(g.paths.prefix(40), id: \.self) { p in
            Button { openFile(p) } label: {
              Text(p).font(.system(size: Zoom.s * 11.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.leading, z(16))
          }
          if g.paths.count > 40 { Text("and \(g.paths.count - 40) more").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary).padding(.leading, z(16)) }
        }
      }
    }
    .padding(.top, z(2))
  }
}

private struct GuideRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.09 : 0)))
  }
}

/// Asks for the guide once the page has what it needs, and again when the pull request gets a new commit.
struct GuideAsk: View {
  let key: String
  let run: () -> Void
  var body: some View {
    Color.clear.frame(width: 0, height: 0).id(key).onAppear { DispatchQueue.main.async(execute: run) }
  }
}
