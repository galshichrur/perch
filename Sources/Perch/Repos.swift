// More than one repository.
//
// A pull request's number is unique only inside its repository, and the app has always known a pull request by
// one number. So each repository gets a small index of its own, kept for good, and a pull request's id is that
// index times ten million plus its number. The first repository has index 0: its ids are the plain numbers, so
// everything saved before this existed still fits.
import AppKit
import SwiftUI

enum Repos {
  static let span = 10_000_000
  private static let demoList = ["acme/atlas", "acme/atlas-api", "acme/site"]

  /// The repositories the user picked, in their order.
  static var all: [String] {
    if demo { return CommandLine.arguments.contains("--one") ? [demoList[0]] : demoList }
    let d = UserDefaults.standard
    if let list = d.stringArray(forKey: "repos"), !list.isEmpty { return list }
    let one = Settings.repo
    return one.contains("/") ? [one] : []
  }
  static var many: Bool { all.count > 1 }

  static func save(_ list: [String]) {
    var seen: Set<String> = []
    let clean = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.split(separator: "/").count == 2 && seen.insert($0.lowercased()).inserted }
    UserDefaults.standard.set(clean, forKey: "repos")
    UserDefaults.standard.set(clean.first ?? "", forKey: "repo")
    for r in clean { _ = index(r) }
  }

  /// The search words that keep a GitHub search inside the picked repositories.
  static var query: String { all.map { "repo:\($0)" }.joined(separator: " ") }

  /// The picked repository with this name, whatever the letter case, or nil when it is not one of them.
  static func named(_ name: String?) -> String? {
    guard let low = name?.lowercased() else { return nil }
    return all.first { $0.lowercased() == low }
  }

  private static var table: [String: Int] {
    if demo { return Dictionary(uniqueKeysWithValues: demoList.enumerated().map { ($1, $0) }) }
    var t = UserDefaults.standard.dictionary(forKey: "repoIndex") as? [String: Int] ?? [:]
    // The repository from before there could be several keeps the plain numbers.
    if t.isEmpty, Settings.repo.contains("/") { t[Settings.repo.lowercased()] = 0; UserDefaults.standard.set(t, forKey: "repoIndex") }
    return t
  }
  static func index(_ repo: String) -> Int {
    var t = table
    let key = demo ? repo : repo.lowercased()
    if let i = t[key] { return i }
    let i = (t.values.max() ?? -1) + 1
    t[key] = i
    UserDefaults.standard.set(t, forKey: "repoIndex")
    return i
  }
  static func id(_ repo: String, _ number: Int) -> Int { index(repo) * span + number }
  static func number(of id: Int) -> Int { id % span }
  static func repo(of id: Int) -> String {
    let i = id / span
    let low = table.first { $0.value == i }?.key ?? ""
    return all.first { $0.lowercased() == low.lowercased() } ?? low
  }

  /// The name to show: just the repository, or with its owner when two picked ones share a name.
  static func short(_ repo: String) -> String {
    let name = repo.split(separator: "/").last.map(String.init) ?? repo
    return all.filter { $0.split(separator: "/").last.map(String.init)?.lowercased() == name.lowercased() }.count > 1 ? repo : name
  }
  static func shortName(_ repo: String) -> String { repo.split(separator: "/").last.map(String.init) ?? repo }

  /// Repositories worth offering: the ones where this person has open pull requests, most first, then the ones
  /// they pushed to last.
  static func suggest() async -> [(name: String, open: Int)] {
    async let mine = run(Config.gh, ["search", "prs", "--author", "@me", "--state", "open", "--limit", "100", "--json", "repository"], timeout: 30)
    async let recent = run(Config.gh, ["api", "user/repos?sort=pushed&per_page=15", "-q", ".[].full_name"], timeout: 30)
    var count: [String: Int] = [:]
    if let arr = try? JSONSerialization.jsonObject(with: Data((await mine).out.utf8)) as? [[String: Any]] {
      for o in arr { if let n = (o["repository"] as? [String: Any])?["nameWithOwner"] as? String { count[n, default: 0] += 1 } }
    }
    var list = count.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { (name: $0.key, open: $0.value) }
    for n in (await recent).out.split(separator: "\n").map(String.init) where !list.contains(where: { $0.name == n }) { list.append((n, 0)) }
    return Array(list.prefix(12))
  }
  static func owner(_ repo: String) -> String { repo.split(separator: "/").first.map(String.init) ?? "" }
}

extension PRStore {
  private static let namingsURL = Config.supportDir.appendingPathComponent("names-v2.json")

  func loadNamings() {
    if demo { return }
    if let d = try? Data(contentsOf: Self.namingsURL), let v = try? JSONDecoder().decode([String: Naming].self, from: d) { namings = v; return }
    // From before there could be several: one file for your own, one for the ones you review.
    guard let first = Repos.all.first else { return }
    for (file, key) in [("names.json", first), ("names-review.json", "r:" + first)] {
      if let d = try? Data(contentsOf: Config.supportDir.appendingPathComponent(file)), let v = try? JSONDecoder().decode(Naming.self, from: d) { namings[key] = v }
    }
  }
  /// A link inside a pull request: one to a pull request of a picked repository opens here, anything else in the browser.
  func follow(_ url: URL) {
    let parts = url.path.split(separator: "/").map(String.init)
    if url.host == "github.com", parts.count >= 4, parts[2] == "pull", let n = Int(parts[3]), let repo = Repos.named(parts[0] + "/" + parts[1]) {
      open(Repos.id(repo, n))
    } else {
      openLink(url.absoluteString)
    }
  }
  func saveNamings() {
    if let d = try? JSONEncoder().encode(namings) { try? d.write(to: Self.namingsURL, options: .atomic) }
  }
}

/// One repository's part of the list.
struct RepoSection: Identifiable {
  let id: String  // owner/name
  let groups: [[PR]]
  var all: [PR] { groups.flatMap { $0 } }
  var needs: Int { all.filter(\.needsYou).count }
}

/// The line that opens a part of the list. Every part uses it, the closed pull requests too, so they read as one list.
struct SectionHead<Mark: View, Tail: View>: View {
  let title: String
  var count: Int? = nil
  let open: Bool
  var fixed = false
  var help = ""
  let toggle: () -> Void
  @ViewBuilder var mark: Mark
  @ViewBuilder var tail: Tail
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: z(8)) {
        mark
        Text(title).font(.system(size: Zoom.s * 14, weight: .semibold)).lineLimit(1)
        if let count { Text("\(count)").font(.system(size: Zoom.s * 12, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.secondary) }
        Spacer(minLength: z(8))
        tail
        Image(systemName: "chevron.right").font(.system(size: Zoom.s * 9.5, weight: .bold)).foregroundStyle(.tertiary)
          .rotationEffect(.degrees(open ? 90 : 0)).frame(width: z(14)).opacity(fixed ? 0 : 1)
      }
      // The mark lines up with the marks inside the cards under it.
      .padding(.horizontal, z(14)).frame(height: z(32))
      .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Color.primary.opacity(h.v && !fixed ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { Hover.set(h, $0) }.disabled(fixed).help(help)
  }
}

/// A repository's part of the list. Folded, it still says how things stand: a dot for every pull request.
struct RepoHead: View {
  let section: RepoSection
  let open: Bool
  let review: Bool
  let solo: Bool
  var small = false  // the small views: the name alone, no colored tile
  let toggle: () -> Void

  var body: some View {
    let prs = section.all
    SectionHead(title: Repos.short(section.id), count: prs.count, open: open, fixed: solo,
                help: solo ? section.id : (open ? "Fold \(section.id)" : "Show the pull requests of \(section.id)"), toggle: toggle) {
      if !small { RepoTile(repo: section.id, size: 20) }
    } tail: {
      if !open {
        HStack(spacing: z(4)) {
          ForEach(prs.prefix(14)) { p in Circle().fill(p.dot).frame(width: z(7), height: z(7)).opacity(p.status == .checking ? 0.45 : 1) }
        }
      }
    }
  }
}

/// Which repository the list shows: all of them, or one. One control, at the right of the bar.
struct RepoMenu: View {
  @ObservedObject var store: PRStore
  let nav: Nav
  @ObservedObject private var listNav: ListNav

  init(store: PRStore, nav: Nav) {
    self.store = store; self.nav = nav
    self._listNav = ObservedObject(wrappedValue: nav.list)
  }

  var body: some View {
    let all = listNav.side == .finish ? FinishLine.everything(store) : listNav.side == .team ? store.team : listNav.side == .review ? store.asks : store.prs
    Menu {
      item(nil, "All repositories", all.count, 0)
      Divider()
      ForEach(Array(Repos.all.enumerated()), id: \.element) { i, r in item(r, Repos.short(r), all.filter { $0.repo == r }.count, i + 1) }
    } label: {
      HStack(spacing: z(6)) {
        if let f = listNav.focus { RepoTile(repo: f, size: 16) }
        Text(listNav.focus.map(Repos.short) ?? "All repositories").font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: Zoom.s * 9, weight: .semibold)).foregroundStyle(.secondary)
      }
      .foregroundStyle(listNav.focus == nil ? Color.secondary : Color.primary)
      .padding(.horizontal, z(10)).frame(height: z(28))
      .background { if listNav.focus != nil { Capsule().fill(Color.primary.opacity(0.12)) } }
      .contentShape(Capsule())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .help("Show one repository, or all of them")
  }

  private func item(_ repo: String?, _ title: String, _ count: Int, _ key: Int) -> some View {
    let on = Binding(get: { listNav.focus == repo }, set: { _ in listNav.focus = repo })
    let row = Toggle(isOn: on) { Text(count > 0 ? "\(title)   \(count)" : title) }
    return Group {
      if key <= 9 { row.keyboardShortcut(KeyEquivalent(Character("\(key)")), modifiers: [.command, .option]) } else { row }
    }
  }
}

/// A repository's own mark: its first letter on a color that comes from its name. Two repositories of one
/// owner would share the owner's picture, so the mark is the repository's, not the owner's.
struct RepoTile: View {
  let repo: String
  var size: CGFloat = 20
  static func color(_ repo: String) -> Color {
    // Picked repositories take the colors in turn, so no two of them look alike. Others get one from their name.
    let order = [1, 4, 2, 5, 3, 6, 0]
    if let i = Repos.all.firstIndex(where: { $0.lowercased() == repo.lowercased() }) { return Palette.colors[order[i % order.count]].color }
    let n = repo.lowercased().unicodeScalars.reduce(5381) { ($0 &* 33 &+ Int($1.value)) % 100_003 }
    return Palette.colors[order[n % order.count]].color
  }
  var body: some View {
    let name = repo.split(separator: "/").last.map(String.init) ?? repo
    RoundedRectangle(cornerRadius: z(size * 0.3), style: .continuous).fill(Self.color(repo))
      .frame(width: z(size), height: z(size))
      .overlay(Text(name.prefix(1).uppercased()).font(.system(size: Zoom.s * size * 0.58, weight: .heavy, design: .rounded)).foregroundStyle(.white))
  }
}

/// Picking repositories, in the welcome and in Settings: tick the ones you work in, or type one that is not listed.
struct RepoPicker: View {
  @Binding var picked: [String]
  let found: [(name: String, open: Int)]
  var ticked: () -> Void = {}
  @StateObject private var typed = Box("")

  private var names: [String] {
    let low = Set(found.map { $0.name.lowercased() })
    return picked.filter { !low.contains($0.lowercased()) } + found.map(\.name)
  }
  private func isOn(_ r: String) -> Bool { picked.contains { $0.lowercased() == r.lowercased() } }
  private func toggle(_ r: String) {
    withAnimation(.spring(response: 0.28, dampingFraction: 0.62)) {
      if isOn(r) { picked.removeAll { $0.lowercased() == r.lowercased() } } else { picked.append(r) }
    }
    ticked()
  }
  private func add() {
    var r = typed.v.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "https://github.com/", with: "")
    r = r.split(separator: "/").prefix(2).joined(separator: "/")
    guard r.split(separator: "/").count == 2 else { return }
    if !isOn(r) { toggle(r) }
    typed.v = ""
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(names, id: \.self) { r in
        RepoPickRow(repo: r, open: found.first { $0.name == r }?.open ?? 0, on: isOn(r)) { toggle(r) }
      }
      HStack(spacing: 10) {
        Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
          .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        TextField("", text: $typed.v, prompt: Text("Another one: owner/name")).textFieldStyle(.plain).font(.system(size: 13)).labelsHidden().multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).onSubmit(add)
        if typed.v.split(separator: "/").count == 2 {
          Button("Add", action: add).buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 8).frame(height: 38)
    }
  }
}

struct RepoPickRow: View {
  let repo: String
  let open: Int
  let on: Bool
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        RepoTile(repo: repo, size: 24).frame(width: 24, height: 24).scaleEffect(24 / max(z(24), 1)).opacity(on ? 1 : 0.55)
        VStack(alignment: .leading, spacing: 0) {
          Text(Repos.shortName(repo)).font(.system(size: 13.5, weight: on ? .semibold : .regular)).lineLimit(1)
          Text(Repos.owner(repo)).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 6)
        if open > 0 { Text(open == 1 ? "1 open PR" : "\(open) open PRs").font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.secondary) }
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 17))
          .foregroundStyle(on ? Status.approved.color : Color.secondary.opacity(0.6)).scaleEffect(on ? 1 : 0.9)
      }
      .padding(.horizontal, 8).frame(height: 40)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(on ? 0.08 : (h.v ? 0.05 : 0))))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { Hover.set(h, $0) }
  }
}
