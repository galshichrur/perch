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
      read.append(Spot(path: path, lo: lo, hi: hi, title: title.isEmpty ? name(path) : title, check: text(o["check"], 200)))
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
  {"gist":"...","read":[{"path":"...","lines":[first,last],"title":"...","check":"..."}],"skim":[{"title":"...","paths":["..."]}],"risks":["..."]}
  - gist: one plain sentence, at most 22 words: what this change does for the product or the system. Not how.
  - read: the places that decide whether this change is right or wrong: the core new logic, a changed condition, a \
  security or money or data rule, an edge case, a changed contract others rely on. One entry is one place: a path \
  from the list, copied exactly, and the first and last line numbers of that place as given in the changed lines. \
  Order them the way to read them: the heart of the change first, then what depends on it. As few as honestly cover \
  it: 1 or 2 for a small change, up to 7 for a very large one. Never list a test, a doc, a generated file, or an \
  import-only edit here.
    title: 2 to 6 words naming the place. check: one question the reviewer must answer by reading it, concrete to \
  this code, at most 20 words. Not "is it correct?".
  - skim: every other code or config file, in groups by what it does for the change, each with a title of 2 to 6 \
  words ("Call sites updated", "New settings wired in"). Paths copied exactly. Leave tests and docs out.
  - risks: at most 3 short sentences, only for something real you saw in the lines: a missing check, an unhandled \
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
    g.gist = "Stops links an agent run left in the data folder from letting the server read or write files outside it."
    g.read = [
      Spot(path: "Sources/Sync/Queue.swift", lo: 12, hi: 40, title: "Link judgment rules", check: "Does the judge refuse every link that leads outside the data folder, for reads and for writes?"),
      Spot(path: "Sources/Sync/Queue.swift", lo: 53, hi: 75, title: "Data root held open", check: "Can a replaced data folder make this reopen a stale root?"),
      Spot(path: "Sources/Storage/LinkGuard.swift", lo: 36, hi: 62, title: "Read and write holds", check: "Is the file handle always closed before a stray link throws?"),
      Spot(path: "Sources/Storage/DataFS.swift", lo: 56, hi: 80, title: "Guarded entry points", check: "Does any call still fall back to the plain file system on the cloud?"),
    ]
    g.risks = ["The guard depends on a native module. If it is missing, every file operation in the data folder throws."]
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
        out.append("\(i + 1). **\(s.title)**: `\(s.path):\(s.lo)" + (s.hi > s.lo ? "-\(s.hi)`" : "`") + (s.check.isEmpty ? "" : " — " + s.check))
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
  private var asked: Set<String> = []
  private var skips: [String: Set<String>] = [:]

  static var isOn: Bool { UserDefaults.standard.object(forKey: "guide") == nil || UserDefaults.standard.bool(forKey: "guide") }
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
    let file = Self.dir.appendingPathComponent(key + ".json")
    Task {
      let saved = await Task.detached { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Guide.self, from: $0) } }.value
      if let saved, saved.files == files.count { set(key, saved); return }
      let base = await Task.detached { Guide.plain(files) }.value
      set(key, base)
      // A small change needs no reading for you, and neither does one with no code to judge.
      guard !base.small, !base.read.isEmpty, let ai = Assistant.current, !CommandLine.arguments.contains("--demo") else { return }
      thinking.insert(key)
      let data = await Task.detached { Guide.digest(title: title, body: body, files: files, base: base) }.value
      let j = await ai.ask(Guide.voice, data, timeout: 150)
      thinking.remove(key)
      guard let j else { asked.remove(key); return }   // asked again the next time the page opens
      let g = await Task.detached { Guide.merged(base, j, files) }.value
      set(key, g)
      if g.byAI, let d = try? JSONEncoder().encode(g) { try? d.write(to: file, options: .atomic) }
    }
  }

  /// For pictures and tests: a guide put in by hand.
  func put(_ id: Int, _ sha: String, _ g: Guide) { set(Self.key(id, sha), g) }
}

// MARK: - The card

/// The guide on a pull request's page. Whole on the Files tab, where the reading happens. Short on the Conversation
/// tab, where a reviewer lands: what it does, how little there is to read, and one button to start.
struct GuideCard: View {
  let guide: Guide
  var thinking = false
  var compact = false
  var mine = false
  let open: (Guide.Spot) -> Void
  let openFile: (String) -> Void
  @StateObject private var skimOpen = Box(false)
  @StateObject private var skipOpen = Box(false)
  @StateObject private var folded = Box(Set<String>())
  @StateObject private var copied = Box(false)

  var body: some View {
    VStack(alignment: .leading, spacing: z(10)) {
      head
      if !guide.gist.isEmpty {
        Text(guide.gist).font(.system(size: Zoom.s * 13.5)).fixedSize(horizontal: false, vertical: true)
      }
      cover
      if compact {
        if let first = guide.read.first {
          Button { open(first) } label: {
            Label(guide.small ? "Read it" : "Start with \(first.title)", systemImage: "arrow.right")
              .font(.system(size: Zoom.s * 12.5, weight: .semibold)).lineLimit(1)
          }
          .buttonStyle(.borderedProminent).controlSize(.small)
        }
      } else {
        places
        if !guide.risks.isEmpty { risks }
        if !guide.skim.isEmpty { fold("Skim", guide.skimFiles, skimOpen, guide.skim) }
        if !guide.skip.isEmpty { fold("Safe to skip", guide.skipFiles, skipOpen, guide.skip) }
      }
    }
    .padding(z(14))
    .frame(maxWidth: compact ? z(520) : .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Color.primary.opacity(0.045)))
    .accessibilityElement(children: .contain)
  }

  private var head: some View {
    HStack(spacing: z(7)) {
      Image(systemName: "signpost.right.fill").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
      Text(mine ? "What your reviewer needs to read" : "Review guide").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary)
      if thinking {
        ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: z(14), height: z(14))
        Text("Reading the change").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary)
      }
      Spacer(minLength: z(6))
      if !compact {
        Button {
          NSPasteboard.general.clearContents(); NSPasteboard.general.setString(guide.markdown, forType: .string)
          copied.v = true; Feel.play(.copied)
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied.v = false }
        } label: {
          Label(copied.v ? "Copied" : "Copy", systemImage: copied.v ? "checkmark" : "doc.on.doc").font(.system(size: Zoom.s * 11.5, weight: .medium))
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy the guide as Markdown, for the pull request's description")
      }
    }
  }

  /// How much of the pull request there is to read: the honest number, and a bar that shows it.
  private var cover: some View {
    let total = max(guide.total, 1)
    let read = guide.small ? guide.total : min(guide.readLines, guide.total)
    let skip = min(guide.skipLines, guide.total - read)
    let words: String = {
      if guide.small { return "Small change. Read all \(guide.total) \(guide.total == 1 ? "line" : "lines")." }
      let places = guide.read.count == 1 ? "1 place" : "\(guide.read.count) places"
      let files = guide.files == 1 ? "1 file" : "\(guide.files.formatted()) files"
      return "Read \(places): \(read.formatted()) of \(guide.total.formatted()) lines in \(files)"
    }()
    return VStack(alignment: .leading, spacing: z(6)) {
      Text(words).font(.system(size: Zoom.s * 12.5, weight: .semibold).monospacedDigit())
      if !guide.small {
        GeometryReader { geo in
          let w = geo.size.width
          HStack(spacing: 2) {
            Capsule().fill(Color.accentColor).frame(width: max(z(4), w * CGFloat(read) / CGFloat(total)))
            Capsule().fill(Color.primary.opacity(0.28))
            if skip > 0 { Capsule().fill(Color.primary.opacity(0.1)).frame(width: max(z(4), w * CGFloat(skip) / CGFloat(total))) }
          }
        }
        .frame(height: z(4))
        .accessibilityHidden(true)
      }
    }
  }

  private var places: some View {
    VStack(alignment: .leading, spacing: z(2)) {
      ForEach(Array(guide.read.enumerated()), id: \.element.id) { i, s in
        Button { open(s) } label: {
          HStack(alignment: .top, spacing: z(10)) {
            Text("\(i + 1)").font(.system(size: Zoom.s * 11, weight: .bold, design: .rounded)).foregroundStyle(.white)
              .frame(width: z(20), height: z(20)).background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: z(2)) {
              HStack(alignment: .firstTextBaseline, spacing: z(8)) {
                Text(s.title).font(.system(size: Zoom.s * 13, weight: .semibold)).lineLimit(1)
                Text((s.path as NSString).lastPathComponent + ":\(s.lo)" + (s.hi > s.lo ? "–\(s.hi)" : ""))
                  .font(.system(size: Zoom.s * 11, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
              }
              if !s.check.isEmpty {
                Text(s.check).font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                  .multilineTextAlignment(.leading)
              }
            }
            Spacer(minLength: z(6))
            Image(systemName: "chevron.right").font(.system(size: Zoom.s * 9, weight: .semibold)).foregroundStyle(.tertiary).padding(.top, z(5))
          }
          .padding(.vertical, z(6)).padding(.horizontal, z(6))
          .contentShape(Rectangle())
        }
        .buttonStyle(GuideRowStyle())
        .help(s.path)
      }
    }
    .padding(.horizontal, z(-6))
  }

  private var risks: some View {
    VStack(alignment: .leading, spacing: z(5)) {
      ForEach(guide.risks, id: \.self) { r in
        HStack(alignment: .firstTextBaseline, spacing: z(8)) {
          Image(systemName: "exclamationmark.triangle.fill").font(.system(size: Zoom.s * 10.5)).foregroundStyle(Status.waiting.color)
          Text(r).font(.system(size: Zoom.s * 12.5)).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  /// A part of the guide that stays shut until wanted: its groups, and under each group its files.
  private func fold(_ title: String, _ count: Int, _ box: Box<Bool>, _ groups: [Guide.Group]) -> some View {
    VStack(alignment: .leading, spacing: z(4)) {
      Button { box.v.toggle(); Feel.play(.step) } label: {
        HStack(spacing: z(6)) {
          Image(systemName: "chevron.right").font(.system(size: Zoom.s * 9, weight: .bold)).rotationEffect(.degrees(box.v ? 90 : 0))
          Text(title).font(.system(size: Zoom.s * 12, weight: .semibold))
          Text(count == 1 ? "1 file" : "\(count.formatted()) files").font(.system(size: Zoom.s * 12).monospacedDigit()).foregroundStyle(.tertiary)
          if !box.v { Text(groups.map(\.title).joined(separator: " · ")).font(.system(size: Zoom.s * 12)).foregroundStyle(.tertiary).lineLimit(1) }
          Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if box.v {
        ForEach(groups) { g in
          let shut = !folded.v.contains(g.id)
          VStack(alignment: .leading, spacing: z(2)) {
            Button { folded.v.formSymmetricDifference([g.id]) } label: {
              HStack(alignment: .firstTextBaseline, spacing: z(8)) {
                Text(g.title).font(.system(size: Zoom.s * 12.5, weight: .medium))
                Text(g.paths.count == 1 ? (g.paths[0] as NSString).lastPathComponent : "\(g.paths.count)")
                  .font(.system(size: Zoom.s * 11.5).monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                if !g.note.isEmpty { Text(g.note).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail) }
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
                .buttonStyle(.plain).padding(.leading, z(10))
              }
              if g.paths.count > 40 { Text("and \(g.paths.count - 40) more").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.tertiary).padding(.leading, z(10)) }
            }
          }
          .padding(.leading, z(15))
        }
      }
    }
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
