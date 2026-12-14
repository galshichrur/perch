import AppKit
import SwiftUI

/// One place where the branch and its base changed the same lines.
struct Hunk: Identifiable {
  let id: Int
  var mine: [String]
  var base: [String]
  var theirs: [String]
  /// The line each side starts on in its own copy of the file.
  var mineLine = 1
  var theirsLine = 1

  /// What happened here, in words.
  func story(_ base: String) -> String {
    if self.base.isEmpty { return "Both sides added lines at the same place." }
    if mine.isEmpty { return "Your branch removed these lines. \(base) changed them." }
    if theirs.isEmpty { return "\(base) removed these lines. Your branch changed them." }
    let n = self.base.count
    return "Both sides changed the same \(n == 1 ? "line" : "\(n) lines")."
  }

  /// One side next to what was there before: 0 a line both have, 1 a line this side added, 2 a line it removed.
  static func against(_ base: [String], _ side: [String]) -> [(kind: UInt8, text: String)] {
    let d = side.difference(from: base)
    var gone = Set<Int>(), new = Set<Int>()
    for c in d { switch c { case .remove(let o, _, _): gone.insert(o); case .insert(let o, _, _): new.insert(o) } }
    var out: [(UInt8, String)] = [], i = 0, j = 0
    while i < base.count || j < side.count {
      if i < base.count, gone.contains(i) { out.append((2, base[i])); i += 1 }
      else if j < side.count, new.contains(j) { out.append((1, side[j])); j += 1 }
      else if j < side.count { out.append((0, side[j])); i += 1; j += 1 }
      else { break }
    }
    return out
  }
}

/// A commit that changed a file on one side.
struct Touch: Identifiable { let id: String; let who: String; let when: String; let what: String }

/// What to keep for one conflict. Both puts the base's lines first, then the branch's own.
enum Pick: String, CaseIterable { case mine, both, theirs }

struct ClashFile: Identifiable {
  enum Part { case text([String]), hunk(Hunk) }
  let path: String
  var mode = "100644"
  var parts: [Part] = []
  /// Set when this file cannot be settled by picking sides, with the reason in words.
  var why: String?
  /// The newest commits that changed this file on each side since the branch started.
  var mineLog: [Touch] = []
  var theirsLog: [Touch] = []
  var id: String { path }
  var hunks: [Hunk] { parts.compactMap { if case .hunk(let h) = $0 { return h } else { return nil } } }

  /// Reads a file that git wrote with conflict marks in it.
  static func parse(_ path: String, _ text: String) -> ClashFile {
    var f = ClashFile(path: path)
    var plain: [String] = [], h = Hunk(id: 0, mine: [], base: [], theirs: [])
    var at = 0  // 0 outside a conflict, 1 the branch's side, 2 the common start, 3 the base's side
    var n = 0, mineAt = 1, theirsAt = 1
    func mark(_ line: String, _ m: String) -> Bool { line.hasPrefix(m) && (line.count == 7 || line.dropFirst(7).first == " " || line.dropFirst(7).first == "\r") }
    for line in text.components(separatedBy: "\n") {
      switch at {
      case 0 where mark(line, "<<<<<<<"):
        if !plain.isEmpty { f.parts.append(.text(plain)); plain = [] }
        h = Hunk(id: n, mine: [], base: [], theirs: [], mineLine: mineAt, theirsLine: theirsAt); at = 1
      case 1 where mark(line, "|||||||"): at = 2
      case 1 where mark(line, "======="), 2 where mark(line, "======="): at = 3
      case 3 where mark(line, ">>>>>>>"):
        f.parts.append(.hunk(h)); n += 1; at = 0
      case 0: plain.append(line); mineAt += 1; theirsAt += 1
      case 1: h.mine.append(line); mineAt += 1
      case 2: h.base.append(line)
      default: h.theirs.append(line); theirsAt += 1
      }
    }
    if at != 0 { f.why = "This file could not be read" }
    if !plain.isEmpty { f.parts.append(.text(plain)) }
    if n == 0, f.why == nil { f.why = "One side deleted or moved this file" }
    return f
  }

  /// The file with every conflict settled the way it was picked. Nil while a pick is missing.
  func settled(_ picks: [String: Pick]) -> String? {
    var out: [String] = []
    for p in parts {
      switch p {
      case .text(let lines): out += lines
      case .hunk(let h):
        guard let pick = picks["\(path)#\(h.id)"] else { return nil }
        out += pick == .mine ? h.mine : pick == .theirs ? h.theirs : h.theirs + h.mine
      }
    }
    return out.joined(separator: "\n")
  }
}

/// Settles the conflicts of one pull request. Git does the merge in memory, in the repository's folder on this Mac:
/// no branch is checked out and no file in the folder changes. The result is one merge commit, pushed to the branch.
/// No assistant takes part: every conflict is kept the way the user picked it.
@MainActor
final class Clashes: ObservableObject {
  /// `clean`: GitHub reports a conflict, but git on this Mac merges with none. A merge driver in the repository's
  /// git settings settles the file by itself, and GitHub does not run it. The merge is ready to push as it is.
  enum Step: Equatable { case reading, ready, clean, pushing, failed(String) }
  @Published private(set) var files: [ClashFile] = []
  @Published private(set) var picks: [String: Pick] = [:]
  @Published private(set) var step: Step = .reading
  private(set) var pr: PR?
  /// How many commits each side has that the other does not.
  @Published var ahead = 0
  @Published var behind = 0
  private var folder = "", tree = "", headOid = "", baseOid = ""
  private static let git = "/usr/bin/git"

  var total: Int { files.reduce(0) { $0 + $1.hunks.count } }
  var picked: Int { files.reduce(0) { n, f in n + f.hunks.filter { picks["\(f.path)#\($0.id)"] != nil }.count } }
  var stuck: [ClashFile] { files.filter { $0.why != nil } }
  var canPush: Bool { step == .clean || (step == .ready && total > 0 && picked == total && stuck.isEmpty) }

  func pick(_ f: ClashFile, _ h: Hunk, _ p: Pick) {
    guard step == .ready else { return }
    picks["\(f.path)#\(h.id)"] = p; Feel.play(.picked)
  }
  func pickAll(_ p: Pick) {
    guard step == .ready else { return }
    Feel.play(.picked)
    for file in files { for hunk in file.hunks { picks["\(file.path)#\(hunk.id)"] = p } }
  }

  private func g(_ args: [String], env: [String: String] = [:], timeout: TimeInterval = 60) async -> (out: String, ok: Bool) {
    await run(Self.git, ["-C", folder, "-c", "core.hooksPath=/dev/null"] + args, timeout: timeout, mergeErr: true, env: env)
  }

  func load(_ pr: PR) {
    guard self.pr == nil else { return }
    self.pr = pr
    if demo { files = Self.demoFiles; ahead = 6; behind = 14; preselect(); step = .ready; return }
    Task { await compare(pr, in: Config.localRepo(pr.repo)) }
  }

  func read(_ pr: PR, in where_: String) async {
    guard self.pr == nil else { return }
    self.pr = pr
    await compare(pr, in: where_)
  }

  private func compare(_ pr: PR, in where_: String) async {
    folder = where_
    do {
      guard !folder.isEmpty else { step = .failed("Add this repository's folder as a project in Settings to settle conflicts here."); return }
      guard await g(["fetch", "-q", "origin", pr.base, pr.head], timeout: 120).ok else { step = .failed("Could not read the branches from GitHub."); return }
      let tips = await g(["rev-parse", "origin/\(pr.head)", "origin/\(pr.base)"]).out.split(separator: "\n").map(String.init)
      guard tips.count == 2 else { step = .failed("Could not find the branch on this Mac."); return }
      (headOid, baseOid) = (tips[0], tips[1])
      let m = await g(["-c", "merge.conflictStyle=zdiff3", "merge-tree", "--write-tree", "-z", "--no-messages", headOid, baseOid])
      let rec = m.out.split(separator: "\0").map(String.init)
      guard let first = rec.first, first.count >= 40, !first.contains(" ") else { step = .failed("Git could not compare the branches."); return }
      tree = first
      // Each record: mode, object, stage, then a tab and the path. Stage 2 is the branch, 3 is the base.
      var modes: [String: String] = [:], order: [String] = []
      for r in rec.dropFirst() {
        guard let tab = r.firstIndex(of: "\t") else { continue }
        let head = r[..<tab].split(separator: " "), path = String(r[r.index(after: tab)...])
        guard head.count == 3 else { continue }
        if modes[path] == nil { order.append(path) }
        if modes[path] == nil || head[2] == "2" { modes[path] = String(head[0]) }
      }
      if order.isEmpty {
        let n = await g(["rev-list", "--left-right", "--count", "\(headOid)...\(baseOid)"]).out.split(whereSeparator: { $0 == "\t" || $0 == "\n" }).compactMap { Int($0) }
        if n.count == 2 { (ahead, behind) = (n[0], n[1]) }
        // Nothing of the base is missing from the branch: there is nothing to merge, and GitHub is only behind.
        step = behind == 0 ? .failed("No conflicts are left. GitHub may need a moment to see it.") : .clean
        return
      }
      var read: [ClashFile] = []
      for path in order {
        let c = await g(["cat-file", "-p", "\(tree):\(path)"])
        var f = c.ok && !c.out.isEmpty && !c.out.contains("\0") ? ClashFile.parse(path, c.out) : ClashFile(path: path, why: "Not a text file, or one side deleted it")
        f.mode = modes[path] ?? "100644"
        read.append(f)
      }
      // Who changed each file on each side, and how far the two have moved apart. Read after the conflicts, so a slow answer never holds the page.
      let fork = await g(["merge-base", headOid, baseOid]).out.trimmingCharacters(in: .whitespacesAndNewlines)
      if fork.count >= 40 {
        let n = await g(["rev-list", "--left-right", "--count", "\(headOid)...\(baseOid)"]).out.split(whereSeparator: { $0 == "\t" || $0 == "\n" }).compactMap { Int($0) }
        if n.count == 2 { (ahead, behind) = (n[0], n[1]) }
        for i in read.indices {
          read[i].mineLog = await log(fork, headOid, read[i].path)
          read[i].theirsLog = await log(fork, baseOid, read[i].path)
        }
      }
      files = read
      preselect()
      step = .ready
    }
  }

  private func log(_ from: String, _ to: String, _ path: String) async -> [Touch] {
    let r = await g(["log", "-n", "3", "--format=%h%x1f%an%x1f%ar%x1f%s", "\(from)..\(to)", "--", path])
    guard r.ok else { return [] }
    return r.out.split(separator: "\n").compactMap { l in
      let p = l.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
      return p.count == 4 ? Touch(id: p[0], who: p[1], when: p[2], what: p[3]) : nil
    }
  }

  /// Where both sides only added lines at the same place, keeping both is nearly always what is wanted, so it starts
  /// picked. It is shown like any other pick and can be changed.
  private func preselect() {
    for f in files { for h in f.hunks where h.base.isEmpty && !h.mine.isEmpty && !h.theirs.isEmpty { picks["\(f.path)#\(h.id)"] = .both } }
  }

  /// Writes the picked sides as one merge commit on top of the branch and pushes it. Returns true when it is on GitHub.
  func push() async -> Bool {
    guard canPush, let pr else { return false }
    step = .pushing
    if demo { try? await Task.sleep(nanoseconds: 900_000_000); return true }
    func fail(_ s: String) -> Bool { step = .failed(s); return false }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("perch-clash-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let index = ["GIT_INDEX_FILE": tmp.appendingPathComponent("index").path]
    guard await g(["read-tree", tree], env: index).ok else { return fail("Git could not start the merge.") }
    for (i, f) in files.enumerated() {
      guard let text = f.settled(picks), let data = text.data(using: .utf8) else { return fail("A conflict has no pick yet.") }
      let file = tmp.appendingPathComponent("f\(i)")
      guard (try? data.write(to: file)) != nil else { return fail("Could not write the file.") }
      let blob = await g(["hash-object", "-w", "--no-filters", file.path]).out.trimmingCharacters(in: .whitespacesAndNewlines)
      guard blob.count >= 40, await g(["update-index", "--add", "--cacheinfo", "\(f.mode),\(blob),\(f.path)"], env: index).ok else { return fail("Git could not save \(f.path).") }
    }
    let made = await g(["write-tree"], env: index).out.trimmingCharacters(in: .whitespacesAndNewlines)
    guard made.count >= 40 else { return fail("Git could not build the merge.") }
    let sign = await g(["config", "--get", "commit.gpgsign"]).out.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    let commit = await g(["commit-tree", made, "-p", headOid, "-p", baseOid, "-m", "Merge branch '\(pr.base)' into \(pr.head)"] + (sign ? ["-S"] : []))
    let oid = commit.out.split(separator: "\n").last.map(String.init) ?? ""
    guard commit.ok, oid.count >= 40 else { return fail("Git could not make the commit: \(commit.out.split(separator: "\n").last ?? "")") }
    let sent = await g(["push", "-q", "origin", "\(oid):refs/heads/\(pr.head)"], timeout: 120)
    guard sent.ok else {
      let said = sent.out.lowercased()
      return fail(said.contains("rejected") || said.contains("fetch first") ? "The branch changed on GitHub since this page opened. Open it again." : "GitHub refused the push: \(sent.out.split(separator: "\n").last ?? "")")
    }
    return true
  }
}

extension PRStore {
  func openClash(_ pr: PR) {
    clashPage = Clashes()
    clashPage.load(pr)
    nav.clash = pr.id
  }

  func pushClash() {
    let page = clashPage
    guard let pr = page.pr, nav.clash == pr.id, page.canPush else { return }
    Task {
      guard clashPage === page, nav.clash == pr.id, page.canPush else { return }
      guard await page.push() else { Feel.play(.failed); return }
      Feel.play(.settled)
      if clashPage === page { nav.clash = nil }
      flash("Conflicts settled in #\(pr.number)", for: 4)
      settledClash(pr.id)
    }
  }
}

private let mineColor = Color(red: 0.30, green: 0.60, blue: 1.00)
private let theirsColor = Color(red: 0.95, green: 0.62, blue: 0.20)

/// The title row of the conflicts page.
struct ClashBar: View {
  @ObservedObject var store: PRStore
  let id: Int
  var desk = false

  var body: some View {
    let pr = store.find(id)
    HStack(spacing: z(8)) {
      Button { store.nav.clash = nil } label: {
        HStack(spacing: z(4)) {
          Image(systemName: desk ? "xmark" : "chevron.left").font(.system(size: Zoom.s * 11, weight: .bold))
          if !desk { Text("PRs").font(.system(size: Zoom.s * 12, weight: .semibold)) }
        }
        .padding(.horizontal, desk ? z(8) : z(10)).frame(height: z(26))
        .glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
      }
      .buttonStyle(.plain).help(desk ? "Close (Esc)" : "Back to the list (Esc)")
      Text("#\(String(Repos.number(of: id)))  Conflicts with \(pr?.base ?? "main")")
        .font(.system(size: Zoom.s * 13, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).allowsHitTesting(false)
      Spacer()
      if let pr {
        Button { openLink(pr.url + "/conflicts") } label: {
          Image(systemName: "safari").font(.system(size: Zoom.s * 11, weight: .semibold))
            .frame(width: z(26), height: z(26)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help("Settle them on GitHub instead")
      }
    }
  }
}

/// Every conflict of one pull request, each with its two sides and three ways to keep them. One button pushes the result.
struct ClashPage: View {
  @ObservedObject var store: PRStore
  @ObservedObject var clashes: Clashes
  let id: Int

  private var base: String { clashes.pr?.base ?? "main" }
  private var head: String { clashes.pr?.head ?? "" }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { g in
        ScrollViewReader { proxy in
          ScrollView(showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: z(8)) {
              top { path in withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(path, anchor: .top) } }
              ForEach(clashes.files) { f in file(f, wide: g.size.width >= z(820)).id(f.path) }
            }
            .padding(.horizontal, z(10)).padding(.bottom, z(10))
            .background(QuietScroller())
          }
        }
      }
      foot
    }
  }

  private func chip(_ name: String, _ color: Color) -> some View {
    Text(name).font(.system(size: Zoom.s * 11, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
      .padding(.horizontal, z(7)).frame(height: z(20)).foregroundStyle(color)
      .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: z(6), style: .continuous))
  }

  private func top(_ go: @escaping (String) -> Void) -> some View {
    Card(tint: Status.blocked.color) {
      VStack(alignment: .leading, spacing: z(10)) {
        HStack(spacing: z(10)) {
          Image(systemName: "arrow.triangle.merge").font(.system(size: Zoom.s * 14, weight: .bold)).foregroundStyle(.white)
            .frame(width: z(32), height: z(32)).background(Status.blocked.color.opacity(0.85), in: RoundedRectangle(cornerRadius: z(9), style: .continuous))
          VStack(alignment: .leading, spacing: z(2)) {
            Text(clashes.pr?.title ?? "").font(.system(size: Zoom.s * 14, weight: .semibold)).lineLimit(1)
            Text(headline).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }
        if clashes.step != .reading, !clashes.files.isEmpty {
          // Which branch goes into which, and how far apart they are.
          HStack(spacing: z(6)) {
            chip(base, theirsColor)
            Image(systemName: "arrow.right").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(.tertiary)
            chip(head, mineColor)
            if clashes.behind > 0 {
              Text("\(base) has \(clashes.behind) new \(clashes.behind == 1 ? "commit" : "commits"), yours has \(clashes.ahead)")
                .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
          }
          Text("Git could merge every other file by itself. In the places below both branches changed the same lines, so it needs you to say which to keep. Nothing is pushed until you press Resolve and push, and \(base) itself does not change.")
            .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          VStack(spacing: z(2)) {
            ForEach(clashes.files) { f in
              let left = f.hunks.filter { clashes.picks["\(f.path)#\($0.id)"] == nil }.count
              Button { go(f.path) } label: {
                HStack(spacing: z(7)) {
                  Image(systemName: f.why != nil ? "exclamationmark.triangle.fill" : left == 0 ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.system(size: Zoom.s * 11.5, weight: .semibold))
                    .foregroundStyle(f.why != nil ? Status.waiting.color : left == 0 ? Status.approved.color : Status.blocked.color).frame(width: z(16))
                  Text(f.path).font(.system(size: Zoom.s * 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                  Spacer(minLength: z(8))
                  Text(f.why != nil ? "not here" : "\(f.hunks.count) \(f.hunks.count == 1 ? "conflict" : "conflicts")")
                    .font(.system(size: Zoom.s * 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, z(8)).frame(height: z(24))
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: z(7), style: .continuous))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain).help("Go to this file")
            }
          }
          if clashes.total > 1 {
            HStack(spacing: z(6)) {
              Text("Same answer everywhere").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
              all("Keep mine", .mine, mineColor); all("Keep both", .both, Color.primary); all("Keep \(base)", .theirs, theirsColor)
            }
          }
        }
      }
      .padding(z(10)).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var headline: String {
    switch clashes.step {
    case .reading: return "Reading the conflicts"
    case .failed(let s) where clashes.files.isEmpty: return s
    case .clean: return "Git on this Mac merges \(base) into this branch with no conflict left"
    default:
      let n = clashes.total, f = clashes.files.count
      return "\(n) \(n == 1 ? "conflict" : "conflicts") in \(f) \(f == 1 ? "file" : "files") must be settled before this can merge"
    }
  }

  private func all(_ title: String, _ p: Pick, _ color: Color) -> some View {
    Button { withAnimation(.easeOut(duration: 0.15)) { clashes.pickAll(p) } } label: {
      Text(title).font(.system(size: Zoom.s * 11.5, weight: .semibold)).padding(.horizontal, z(10)).frame(height: z(24))
        .glass(Capsule(), tint: color == Color.primary ? nil : color, plain: Color.primary.opacity(0.1)).contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }

  private func file(_ f: ClashFile, wide: Bool) -> some View {
    Card {
      VStack(alignment: .leading, spacing: z(10)) {
        HStack(spacing: z(6)) {
          Image(systemName: "doc.text").font(.system(size: Zoom.s * 11, weight: .semibold)).foregroundStyle(.secondary)
          Text(f.path).font(.system(size: Zoom.s * 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          let left = f.hunks.filter { clashes.picks["\(f.path)#\($0.id)"] == nil }.count
          if f.why == nil {
            Text(left == 0 ? "All picked" : "\(left) of \(f.hunks.count) to pick").font(.system(size: Zoom.s * 11, weight: .semibold))
              .foregroundStyle(left == 0 ? Status.approved.color : Status.blocked.color)
          }
        }
        // Who changed this file on each side, so it is clear where the other lines came from.
        if !f.mineLog.isEmpty || !f.theirsLog.isEmpty {
          VStack(alignment: .leading, spacing: z(3)) {
            ForEach(f.mineLog.prefix(2)) { history("Yours", $0, mineColor) }
            ForEach(f.theirsLog.prefix(2)) { history(base, $0, theirsColor) }
            if f.mineLog.count > 2 || f.theirsLog.count > 2 { Text("and more commits").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary).padding(.leading, z(58)) }
          }
        }
        if let why = f.why {
          Text("\(why). Picking a side cannot settle this one: do it in the branch or on GitHub.").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
        }
        ForEach(Array(f.parts.enumerated()), id: \.offset) { i, part in
          switch part {
          case .text(let lines):
            // Only the lines right next to a conflict are shown, so the eye knows where it is in the file.
            let before = i + 1 < f.parts.count, after = i > 0
            if after { context(Array(lines.prefix(before && lines.count <= 4 ? 4 : 2))) }
            if before, !(after && lines.count <= 4) { context(Array(lines.suffix(2))) }
          case .hunk(let h): hunk(f, h, wide: wide)
          }
        }
      }
      .padding(z(10)).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func history(_ side: String, _ t: Touch, _ color: Color) -> some View {
    HStack(spacing: z(6)) {
      Text(side).font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(color).lineLimit(1).frame(width: z(52), alignment: .leading)
      Text(t.id).font(.system(size: Zoom.s * 10.5, design: .monospaced)).foregroundStyle(.tertiary)
      Text(t.what).font(.system(size: Zoom.s * 11.5)).lineLimit(1).truncationMode(.tail)
      Text("\(t.who), \(t.when)").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(1)
      Spacer(minLength: 0)
    }
  }

  private func context(_ lines: [String]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, l in code(l) }
    }
    .opacity(0.4).padding(.leading, z(52))
  }

  private func code(_ l: String) -> some View {
    Text(l.isEmpty ? " " : l.replacingOccurrences(of: "\t", with: "  ")).font(.system(size: Zoom.s * 11, design: .monospaced))
      .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func hunk(_ f: ClashFile, _ h: Hunk, wide: Bool) -> some View {
    let pick = clashes.picks["\(f.path)#\(h.id)"]
    let set: (Pick) -> Void = { p in withAnimation(.easeOut(duration: 0.15)) { clashes.pick(f, h, p) } }
    let shape = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: z(8))) : AnyLayout(VStackLayout(spacing: z(8)))
    let end = h.mineLine + max(h.mine.count, 1) - 1
    return VStack(alignment: .leading, spacing: z(8)) {
      HStack(spacing: z(6)) {
        Text("Conflict \(h.id + 1) of \(f.hunks.count)").font(.system(size: Zoom.s * 11.5, weight: .bold))
        Text(end > h.mineLine ? "lines \(h.mineLine) to \(end)" : "line \(h.mineLine)").font(.system(size: Zoom.s * 11).monospacedDigit()).foregroundStyle(.tertiary)
        Text(h.story(base)).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 0)
      }
      shape {
        side("Yours", head, h.base, h.mine, h.mineLine, mineColor, on: pick == .mine || pick == .both, dim: pick == .theirs) { set(.mine) }
        side(base, "", h.base, h.theirs, h.theirsLine, theirsColor, on: pick == .theirs || pick == .both, dim: pick == .mine) { set(.theirs) }
      }
      HStack(spacing: z(6)) {
        choice("Keep mine", .mine, pick, mineColor, set)
        choice("Keep both", .both, pick, Color.primary.opacity(0.55), set)
        choice("Keep \(base)", .theirs, pick, theirsColor, set)
        Spacer(minLength: 0)
        Text(pick == nil ? "Nothing picked yet" : pick == .mine ? "The file keeps your lines, \(base)'s are dropped"
             : pick == .theirs ? "The file keeps \(base)'s lines, yours are dropped" : "The file keeps both: \(base)'s lines first, then yours")
          .font(.system(size: Zoom.s * 11)).foregroundStyle(pick == nil ? Status.blocked.color : Color.secondary).lineLimit(1)
      }
      // Keeping both joins two blocks, so the joined lines are shown as they will be in the file.
      if pick == .both {
        VStack(alignment: .leading, spacing: z(4)) {
          Text("The file after").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((h.theirs + h.mine).prefix(40).enumerated()), id: \.offset) { n, l in row(h.mineLine + n, 0, l, n < h.theirs.count ? theirsColor : mineColor) }
          }
        }
        .padding(z(8)).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: z(9), style: .continuous))
      }
    }
    .padding(.top, z(2))
  }

  /// One line of code with its number, and a sign when it was added or removed.
  private func row(_ n: Int?, _ kind: UInt8, _ l: String, _ bar: Color? = nil) -> some View {
    HStack(spacing: 0) {
      if let bar { Rectangle().fill(bar).frame(width: z(2)).padding(.trailing, z(4)) }
      Text(n.map(String.init) ?? "").font(.system(size: Zoom.s * 10, design: .monospaced)).foregroundStyle(.tertiary).frame(width: z(30), alignment: .trailing)
      Text(kind == 1 ? "+" : kind == 2 ? "−" : " ").font(.system(size: Zoom.s * 11, weight: .bold, design: .monospaced))
        .foregroundStyle(kind == 1 ? Status.approved.color : Status.blocked.color).frame(width: z(16))
      code(l).strikethrough(kind == 2, color: Color.primary.opacity(0.4)).opacity(kind == 2 ? 0.55 : 1)
    }
    .frame(height: z(16))
    .background(kind == 1 ? Status.approved.color.opacity(0.14) : kind == 2 ? Status.blocked.color.opacity(0.12) : Color.clear)
  }

  private func side(_ name: String, _ sub: String, _ was: [String], _ lines: [String], _ start: Int, _ color: Color, on: Bool, dim: Bool, _ tap: @escaping () -> Void) -> some View {
    let rows = Array(Hunk.against(was, lines).prefix(80))
    let adds = rows.filter { $0.kind == 1 }.count, dels = rows.filter { $0.kind == 2 }.count
    var n = start - 1
    let numbered: [(n: Int?, kind: UInt8, text: String)] = rows.map { r in
      if r.kind == 2 { return (nil, r.kind, r.text) }
      n += 1
      return (n, r.kind, r.text)
    }
    return Button(action: tap) {
      VStack(alignment: .leading, spacing: z(6)) {
        HStack(spacing: z(6)) {
          Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(on ? color : Color.secondary)
          Text(name).font(.system(size: Zoom.s * 11.5, weight: .bold)).foregroundStyle(color)
          if !sub.isEmpty { Text(sub).font(.system(size: Zoom.s * 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
          Spacer(minLength: 0)
          if adds > 0 { Text("+\(adds)").font(.system(size: Zoom.s * 11, weight: .semibold).monospacedDigit()).foregroundStyle(Status.approved.color) }
          if dels > 0 { Text("−\(dels)").font(.system(size: Zoom.s * 11, weight: .semibold).monospacedDigit()).foregroundStyle(Status.blocked.color) }
        }
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(numbered.enumerated()), id: \.offset) { _, r in row(r.n, r.kind, r.text) }
          if lines.isEmpty, was.isEmpty { Text("Nothing here").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary) }
        }
        .clipShape(RoundedRectangle(cornerRadius: z(5), style: .continuous))
      }
      .padding(z(8)).frame(maxWidth: .infinity, alignment: .leading)
      .background(color.opacity(on ? 0.13 : 0.06), in: RoundedRectangle(cornerRadius: z(9), style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: z(9), style: .continuous).strokeBorder(color.opacity(on ? 0.7 : 0), lineWidth: 1.5))
      .opacity(dim ? 0.4 : 1)
      .contentShape(RoundedRectangle(cornerRadius: z(9), style: .continuous))
    }
    .buttonStyle(.plain).help("Keep this side")
  }

  private func choice(_ title: String, _ p: Pick, _ now: Pick?, _ color: Color, _ set: @escaping (Pick) -> Void) -> some View {
    Button { set(p) } label: {
      Text(title).font(.system(size: Zoom.s * 11.5, weight: .semibold)).lineLimit(1)
        .padding(.horizontal, z(10)).frame(height: z(24))
        .foregroundStyle(now == p ? Color.white : Color.primary)
        .background(now == p ? color : Color.primary.opacity(0.09), in: Capsule()).contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }

  private var foot: some View {
    let busy = clashes.step == .pushing
    return HStack(spacing: z(10)) {
      Group {
        if case .failed(let s) = clashes.step, !clashes.files.isEmpty { Text(s).foregroundStyle(Status.blocked.color) }
        else if clashes.step == .clean {
          Text("GitHub cannot settle this one, but a merge rule in this repository's git settings on your Mac does. One press adds the merge commit \"Merge branch '\(base)' into \(head)\" to your branch.")
        }
        else if !clashes.stuck.isEmpty { Text("\(clashes.stuck.count) \(clashes.stuck.count == 1 ? "file" : "files") cannot be settled here") }
        else if clashes.total > 0 {
          Text(clashes.picked == clashes.total ? "Ready. This adds one merge commit, \"Merge branch '\(base)' into \(head)\", to your branch."
               : "\(clashes.picked) of \(clashes.total) picked. Pick the rest to push.")
        }
      }
      .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(2)
      Spacer(minLength: 0)
      Button { store.pushClash() } label: {
        HStack(spacing: z(6)) {
          if busy { ProgressView().controlSize(.small).scaleEffect(0.7) } else { Image(systemName: "checkmark").font(.system(size: Zoom.s * 11, weight: .bold)) }
          Text(busy ? "Pushing" : clashes.step == .clean ? "Merge and push" : "Resolve and push").font(.system(size: Zoom.s * 12.5, weight: .semibold))
        }
        .padding(.horizontal, z(14)).frame(height: z(30)).foregroundStyle(.white)
        .glass(Capsule(), tint: Status.approved.color, plain: Status.approved.color.opacity(0.85)).contentShape(Capsule())
      }
      .buttonStyle(.plain).disabled(!clashes.canPush).opacity(clashes.canPush || busy ? 1 : 0.4)
      .help(clashes.step == .clean ? "Push the merge to the branch" : clashes.canPush ? "Push the picked sides to the branch" : "Pick a side in every conflict first")
    }
    .padding(.horizontal, z(12)).padding(.vertical, z(8))
  }
}

extension Clashes {
  /// Made-up conflicts for the demo and for pictures.
  static var demoFiles: [ClashFile] {
    let log = """
    # Changelog

    ## This week
    <<<<<<< b412
    - The editor keeps working with no connection.
    ||||||| base
    =======
    - Sign in works with a passkey.
    - Search shows results while you type.
    >>>>>>> main
    - Boards export to a print-ready file.
    - Fixed a crash on the empty state.
    """
    let code = """
    export function saveDraft(doc: Draft) {
      const key = draftKey(doc.id);
    <<<<<<< b412
      queue.push({ key, body: doc.body, at: Date.now() });
      return flushWhenOnline();
    ||||||| base
      return api.save(key, doc.body);
    =======
      return api.save(key, doc.body, { retry: 3 });
    >>>>>>> main
    }

    export function draftKey(id: string) {
      return `draft:${id}`;
    }
    """
    var a = ClashFile.parse("CHANGELOG.md", log), b = ClashFile.parse("src/editor/save.ts", code)
    a.mineLog = [Touch(id: "9c1e4ab", who: "you", when: "2 hours ago", what: "Note the offline editor")]
    a.theirsLog = [Touch(id: "41d07f2", who: "mira", when: "5 hours ago", what: "Passkeys on sign in (#398)"), Touch(id: "b83a6c0", who: "jonas", when: "yesterday", what: "Search shows results while you type (#421)")]
    b.mineLog = [Touch(id: "5fa2d19", who: "you", when: "3 hours ago", what: "Queue saves while offline")]
    b.theirsLog = [Touch(id: "e70b3c8", who: "priya", when: "yesterday", what: "Retry a failed save three times (#405)")]
    return [a, b]
  }
}
