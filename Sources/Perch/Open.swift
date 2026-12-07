// Open a pull request where its work lives: the chat that wrote it in T3 Code, the agent's own session resumed in
// cmux or a terminal, or its folder in an editor. One button on every pull request does it, in the app you pick
// under Settings, Connections. A right-click lists the other apps that can open it.
import AppKit
import SwiftUI

/// An app on this Mac that can open a pull request's work.
enum OpenApp: String, CaseIterable, Identifiable {
  case t3, cmux, terminal, ghostty, orca, cursor, vscode, zed, windsurf
  var id: String { rawValue }

  /// What the app opens.
  enum Kind { case chat, agent, folder }
  var kind: Kind {
    switch self {
    case .t3: return .chat
    case .cmux, .terminal, .ghostty: return .agent
    case .orca, .cursor, .vscode, .zed, .windsurf: return .folder
    }
  }

  var name: String {
    switch self {
    case .t3: return "T3 Code"
    case .cmux: return "cmux"
    case .terminal: return "Terminal"
    case .ghostty: return "Ghostty"
    case .orca: return "Orca"
    case .cursor: return "Cursor"
    case .vscode: return "VS Code"
    case .zed: return "Zed"
    case .windsurf: return "Windsurf"
    }
  }

  /// What a press does, in a few words.
  var does: String {
    switch kind {
    case .chat: return "Opens the chat that wrote it"
    case .agent: return "Resumes the agent's session in its folder"
    case .folder: return "Opens its folder"
    }
  }

  private var bundle: String {
    switch self {
    case .t3: return ""
    case .cmux: return "com.cmuxterm.app"
    case .terminal: return "com.apple.Terminal"
    case .ghostty: return "com.mitchellh.ghostty"
    case .orca: return "com.stablyai.orca"
    case .cursor: return "com.todesktop.230313mzl4w4u92"
    case .vscode: return "com.microsoft.VSCode"
    case .zed: return "dev.zed.Zed"
    case .windsurf: return "com.exafunction.windsurf"
    }
  }

  private static let urlLock = NSLock()
  nonisolated(unsafe) private static var urlCache: [OpenApp: URL?] = [:]
  nonisolated(unsafe) private static var iconCache: [OpenApp: NSImage] = [:]

  /// Fast filesystem path candidates to avoid LaunchServices XPC round-trips on startup.
  private var knownPaths: [String] {
    switch self {
    case .t3: return ["/Applications/T3 Code (Beta).app", "/Applications/T3 Code.app"]
    case .cmux: return ["/Applications/cmux.app"]
    case .terminal: return ["/System/Applications/Utilities/Terminal.app"]
    case .ghostty: return ["/Applications/Ghostty.app"]
    case .orca: return ["/Applications/Orca.app"]
    case .cursor: return ["/Applications/Cursor.app"]
    case .vscode: return ["/Applications/Visual Studio Code.app"]
    case .zed: return ["/Applications/Zed.app"]
    case .windsurf: return ["/Applications/Windsurf.app"]
    }
  }

  var appURL: URL? {
    Self.urlLock.lock()
    if let hit = Self.urlCache[self] { Self.urlLock.unlock(); return hit }
    Self.urlLock.unlock()
    var found: URL?
    let fm = FileManager.default
    for p in knownPaths where fm.fileExists(atPath: p) { found = URL(fileURLWithPath: p); break }
    if found == nil {
      found = self == .t3
        ? NSWorkspace.shared.urlForApplication(toOpen: URL(string: "t3code://threads")!)
        : NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    }
    Self.urlLock.lock(); Self.urlCache[self] = found; Self.urlLock.unlock()
    return found
  }

  /// The apps on this Mac, looked up once.
  static let installed: [OpenApp] = allCases.filter { $0.appURL != nil }

  /// The installed apps you have actually opened, most recently used first (Spotlight's last-used date). Perch
  /// falls back only to these, so it never suggests an app you have never used just because it is installed.
  static let used: [OpenApp] = {
    if demo { return installed }
    let dated = installed.compactMap { a -> (OpenApp, Date)? in
      guard let u = a.appURL, let item = MDItemCreateWithURL(nil, u as CFURL),
            let d = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { return nil }
      return (a, d)
    }
    return dated.sorted { $0.1 > $1.1 }.map(\.0)
  }()

  /// A plain glyph for what a press does, in place of the app's own logo.
  var symbol: String {
    switch kind {
    case .chat: return "bubble.left"
    case .agent: return "terminal"
    case .folder: return "folder"
    }
  }

  /// The app's own icon, loaded lazily per app (not all 9 eagerly on the first row).
  var icon: NSImage? {
    Self.urlLock.lock()
    if let hit = Self.iconCache[self] { Self.urlLock.unlock(); return hit }
    Self.urlLock.unlock()
    guard let u = appURL else { return nil }
    let img = NSWorkspace.shared.icon(forFile: u.path)
    Self.urlLock.lock(); Self.iconCache[self] = img; Self.urlLock.unlock()
    return img
  }
}

/// Which app the button opens in. A choice of yours wins; with none, the app on this Mac you used last.
@MainActor
final class OpenPrefs: ObservableObject {
  static let shared = OpenPrefs()
  @Published private(set) var chosen: OpenApp? = UserDefaults.standard.string(forKey: "openIn").flatMap(OpenApp.init).flatMap { OpenApp.installed.contains($0) ? $0 : nil }
  var app: OpenApp? { chosen ?? OpenApp.used.first }
  func choose(_ a: OpenApp) {
    chosen = a
    UserDefaults.standard.set(a.rawValue, forKey: "openIn")
    Feel.play(.step)
  }
}

/// The folder each pull request's branch is checked out in on this Mac, read in the background after each refresh.
@MainActor
final class Checkouts: ObservableObject {
  static let shared = Checkouts()
  @Published private(set) var byPR: [Int: String] = [:]
  private var generation = 0

  func update(_ prs: [PR]) {
    generation += 1
    let mine = generation
    if demo {
      byPR = Dictionary(prs.map { ($0.id, "/demo/" + $0.head) }, uniquingKeysWith: { a, _ in a })
      return
    }
    let items = prs.filter { !$0.head.isEmpty && !$0.repo.isEmpty }.map { ($0.id, $0.repo, $0.head) }
    Task.detached(priority: .utility) {
      var out: [Int: String] = [:]
      // Build [branch: folder] ONCE per repository instead of scanning worktrees per PR (O(repos + worktrees) vs O(PRs * worktrees)).
      var branchMap: [String: [String: String]] = [:]
      for repo in Set(items.map(\.1)) {
        let main = Config.localRepo(repo)
        guard !main.isEmpty else { branchMap[repo] = [:]; continue }
        var byBranch: [String: String] = [:]
        for folder in [main] + Scan.worktrees(of: main) {
          let br = Scan.branch(of: folder)
          if !br.isEmpty, byBranch[br] == nil { byBranch[br] = folder }
        }
        branchMap[repo] = byBranch
      }
      for (id, repo, head) in items {
        if let f = branchMap[repo]?[head] { out[id] = f }
      }
      let found = out
      await MainActor.run { if mine == self.generation, self.byPR != found { self.byPR = found } }
    }
  }
}

/// Everything Perch knows about where one pull request's work lives.
struct OpenTarget: Equatable {
  var title = ""
  var chats: [Chat] = []
  var session: AgentSession?
  var folder: String?

  var working: Bool { chats.contains(where: \.working) || session?.live == true }
  /// The session's own folder while it is there: an agent resumes a session only where it was started.
  var sessionPlace: String? {
    guard let c = session?.cwd, FileManager.default.fileExists(atPath: c) || demo else { return nil }
    return c
  }
  /// Where an agent starts: the session's folder, else the checkout. An editor opens the checkout first.
  var place: String? { sessionPlace ?? folder }
  var isEmpty: Bool { chats.isEmpty && place == nil }

  /// A terminal needs an agent to run: the writer, or else one on this Mac that Perch may use.
  func can(_ a: OpenApp) -> Bool {
    switch a.kind {
    case .chat: return !chats.isEmpty
    case .folder: return place != nil
    case .agent: return place != nil && (session.map { $0.kind.enabled } ?? !AgentKind.onMac.isEmpty)
    }
  }
  /// The app the button uses: your pick when it can open this, else the app you used most recently that can.
  @MainActor func best(_ prefs: OpenPrefs) -> OpenApp? {
    if let a = prefs.app, can(a) { return a }
    return OpenApp.used.first(where: can)
  }
}

extension PRStore {
  func target(_ id: Int, chats: [Chat]? = nil) -> OpenTarget {
    OpenTarget(title: find(id)?.title ?? "", chats: chats ?? self.chats[id] ?? [], session: Writers.shared.byPR[id], folder: Checkouts.shared.byPR[id])
  }
}

extension AgentKind {
  /// The command that opens a session again, by its id, or the newest one in the folder when there is none.
  func resume(_ id: String?) -> [String] {
    let me = Tools.has(Tools.find(tool)) ? Tools.find(tool) : tool
    switch self {
    case .claude: return id.map { [me, "--resume", $0] } ?? [me, "--continue"]
    case .codex: return id.map { [me, "resume", $0] } ?? [me, "resume", "--last"]
    // Gemini picks a session by "latest" or a number, not by id: the newest one of the folder is the writer's.
    case .gemini: return [me, "--resume", "latest"]
    case .copilot: return id.map { [me, "--resume", $0] } ?? [me, "--continue"]
    case .opencode: return id.map { [me, "--session", $0] } ?? [me, "--continue"]
    }
  }
}

enum Opener {
  /// Opens the pull request's work in one app. A chat picks which of its chats; nil takes the first.
  @MainActor static func open(_ t: OpenTarget, in app: OpenApp, chat: Chat? = nil) {
    Feel.play(.tap)
    if app.kind == .chat {
      if let c = chat ?? t.chats.first { T3.open(c) }
      return
    }
    guard t.can(app), let appURL = app.appURL else { return }
    if app.kind == .folder, let folder = t.folder ?? t.place {
      NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
      return
    }
    // The writer's agent, or the first one on this Mac when no session was found: it opens the newest
    // conversation of that folder.
    guard let place = t.place, let kind = t.session?.kind ?? AgentKind.onMac.first else { return }
    let command = kind.resume(t.session?.id).map(quote).joined(separator: " ")
    if selfTestLog != nil { selfTestLog!.append("open \(app.rawValue) \(command)"); return }
    switch app {
    case .ghostty:
      let c = NSWorkspace.OpenConfiguration()
      c.createsNewApplicationInstance = true
      c.arguments = ["--working-directory=\(place)", "-e", "/bin/zsh", "-lc", command]
      NSWorkspace.shared.openApplication(at: appURL, configuration: c)
    default:
      // Terminal and cmux run a .command file they are handed, with no permission to ask for. cmux takes commands
      // on its socket only from programs started inside it, so the file is the way in from outside.
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("perch-open-\(UUID().uuidString.prefix(8)).command")
      let script = "#!/bin/zsh -l\nrm -f \(quote(file.path))\ncd \(quote(place)) || exit 1\nexec \(command)\n"
      guard FileManager.default.createFile(atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else { return }
      NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        if error != nil { try? FileManager.default.removeItem(at: file) }
      }
    }
  }

  private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// Pure value-driven open button with zero `@ObservedObject` subscriptions, preserving `PRRow: Equatable`.
struct RowOpenButton: View, Equatable {
  let target: OpenTarget
  let app: OpenApp
  var size: CGFloat = 24
  var glass = false
  @StateObject private var picking = Box(false)
  @StateObject private var h = Box(false)

  static func == (a: RowOpenButton, b: RowOpenButton) -> Bool {
    a.target == b.target && a.app == b.app && a.size == b.size && a.glass == b.glass
  }

  var body: some View {
    Button { if app == .t3 && target.chats.count > 1 { picking.v.toggle() } else { Opener.open(target, in: app) } } label: {
      Image(systemName: app.symbol)
      .font(.system(size: z(size) * 0.5, weight: .medium))
      .foregroundStyle(h.v ? .primary : .secondary)
      .frame(width: z(size), height: z(size))
      .background(Circle().fill(Color.primary.opacity(glass ? 0 : (h.v ? 0.12 : 0))))
      .glass(Circle(), plain: Color.primary.opacity(0.08), on: glass)
      .overlay(alignment: .topTrailing) {
        if target.working { Circle().fill(Color.accentColor).frame(width: z(7), height: z(7)).overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)) }
      }
      .contentShape(Circle())
    }
    .buttonStyle(Press())
    .onHover { Hover.set(h, $0) }
    .help(openHelp(target, app))
    .contextMenu { openMenu(target) }
    .popover(isPresented: $picking.v, arrowEdge: .bottom) { openChatList(target) { picking.v = false } }
  }
}

private func openHelp(_ t: OpenTarget, _ app: OpenApp) -> String {
  var s = "Open in \(app.name)"
  if app.kind == .chat, t.chats.count == 1 { s += ": " + t.chats[0].title }
  else if app.kind == .agent, let w = t.session { s += ": resumes \(w.kind.title)" + (w.title.isEmpty ? "" : ", \"\(w.title)\"") }
  if t.working { s += " (working now)" }
  return s + ". Right-click for other apps"
}

@MainActor @ViewBuilder private func openMenu(_ t: OpenTarget) -> some View {
  ForEach(OpenApp.installed.filter { t.can($0) }) { a in
    if a == .t3 && t.chats.count > 1 {
      Menu("Open in T3 Code") { ForEach(t.chats.prefix(8)) { c in Button(c.title) { Opener.open(t, in: .t3, chat: c) } } }
    } else {
      Button("Open in \(a.name)") { Opener.open(t, in: a) }
    }
  }
  Divider()
  Button("Choose the Default App…") { SetupView.open(.connections) }
}

@MainActor private func openChatList(_ t: OpenTarget, dismiss: @escaping () -> Void) -> some View {
  VStack(alignment: .leading, spacing: 0) {
    ForEach(t.chats.prefix(8)) { c in
      Button { dismiss(); Opener.open(t, in: .t3, chat: c) } label: {
        HStack(spacing: z(8)) {
          Circle().fill(c.working ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: z(6), height: z(6))
          Text(c.title).font(.system(size: Zoom.s * 12.5, weight: .medium)).lineLimit(1)
          Spacer(minLength: z(8))
          Text(ago(c.updated)).font(.system(size: Zoom.s * 11, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, z(10)).frame(height: z(30)).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }
  .padding(z(6)).frame(minWidth: z(240), maxWidth: z(360))
}

/// The one button: the icon of the app it opens in. A press opens the work there; a right-click lists the other
/// apps that can. It shows only when there is something to open, and a blue dot says an agent is at work in it.
struct OpenButton: View {
  @ObservedObject var store: PRStore
  let id: Int
  /// The chats to offer. Nil: the pull request's own. A stack passes the chats its pull requests share.
  var chats: [Chat]? = nil
  var size: CGFloat = 24
  var glass = false
  @ObservedObject private var prefs = OpenPrefs.shared
  @ObservedObject private var writers = Writers.shared
  @ObservedObject private var checkouts = Checkouts.shared

  var body: some View {
    let t = store.target(id, chats: chats)
    if !t.isEmpty, let app = t.best(prefs) {
      RowOpenButton(target: t, app: app, size: size, glass: glass).equatable()
    }
  }
}

/// Settings, Connections: the apps that open a pull request, with the default marked. One press picks it.
struct OpenInRows: View {
  @ObservedObject private var prefs = OpenPrefs.shared
  var body: some View {
    VStack(spacing: 0) {
      if OpenApp.installed.isEmpty {
        Text("No app that opens a pull request's work is on this Mac.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
          .padding(.horizontal, z(14)).frame(minHeight: z(48), alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
      }
      ForEach(Array(OpenApp.installed.enumerated()), id: \.element) { i, a in
        if i > 0 { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1).padding(.leading, z(56)) }
        let on = prefs.app == a
        Button { prefs.choose(a) } label: {
          HStack(spacing: z(12)) {
            Group { if let img = a.icon { Image(nsImage: img).resizable().interpolation(.high).scaledToFit() } }
              .frame(width: z(30), height: z(30))
            VStack(alignment: .leading, spacing: z(1)) {
              Text(a.name).font(.system(size: Zoom.s * 13.5, weight: .semibold))
              Text(a.does).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: z(8))
            if on { Text("Default").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(Status.approved.color) }
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: Zoom.s * 16))
              .foregroundStyle(on ? Status.approved.color : Color.secondary.opacity(0.5))
          }
          .padding(.horizontal, z(14)).frame(minHeight: z(52)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
  }
}
