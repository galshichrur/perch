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
    case .chat: return "ellipsis.bubble"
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
/// At rest it is one quiet glyph. A press opens a card to its right (or wherever there is room) that names the app
/// the pull request was built in and lists every way back into that work. Nothing opens until you pick a line of the card.
struct RowOpenButton: View, Equatable {
  let target: OpenTarget
  let app: OpenApp
  var size: CGFloat = 24
  var glass = false
  @StateObject private var card = Box(false)
  @StateObject private var anchor = Box<NSView?>(nil)
  @StateObject private var h = Box(false)

  static func == (a: RowOpenButton, b: RowOpenButton) -> Bool {
    a.target == b.target && a.app == b.app && a.size == b.size && a.glass == b.glass
  }

  /// The other apps that can open it: only ones you use, and never the chat app (its chats are listed by name).
  private var others: [OpenApp] { OpenApp.used.filter { $0.kind != .chat && target.can($0) } }

  var body: some View {
    let on = h.v || card.v
    Button {
      guard let v = anchor.v else { return }
      card.v = true
      OpenCardPanel.shared.toggle(v, rect: v.bounds, target: target, app: app) { card.v = false }
    } label: {
      Image(systemName: app.symbol).font(.system(size: z(size) * 0.5, weight: .regular))
      .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
      .frame(width: z(size), height: z(size))
      .background(Circle().fill(Color.primary.opacity(glass ? 0 : (on ? 0.1 : 0))))
      .glass(Circle(), plain: Color.primary.opacity(0.08), on: glass)
      .overlay(alignment: .topTrailing) {
        if target.working {
          Circle().fill(Color.accentColor).frame(width: z(6), height: z(6))
            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)).offset(x: z(1), y: z(-1))
        }
      }
      .contentShape(Circle())
      .animation(.spring(response: 0.26, dampingFraction: 0.72), value: on)
    }
    .buttonStyle(Press())
    .background(AnchorView(box: anchor))
    .onHover { Hover.set(h, $0) }
    .contextMenu { openMenu(target) }
  }
}

/// Hands a SwiftUI view's AppKit view out, for a window to be placed beside it.
private struct AnchorView: NSViewRepresentable {
  let box: Box<NSView?>
  func makeNSView(context: Context) -> NSView { let v = NSView(); DispatchQueue.main.async { box.v = v }; return v }
  func updateNSView(_ v: NSView, context: Context) {}
}

/// The open card. On top, where the pull request was built. Under it, the chats that wrote it, the working one
/// first, then the other ways in. Every line is a button across its whole width.
private struct OpenCard: View {
  let target: OpenTarget
  let first: OpenApp
  let others: [OpenApp]
  let dismiss: () -> Void
  @StateObject private var arrived = Box(false)

  private var chats: [Chat] { Array(target.chats.prefix(8)) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.padding(.horizontal, z(8)).padding(.top, z(6)).padding(.bottom, z(8))
      if !chats.isEmpty || !others.isEmpty { rule }
      VStack(alignment: .leading, spacing: z(1)) {
        ForEach(Array(chats.enumerated()), id: \.element.id) { i, c in
          CardRow(title: c.title.isEmpty ? "Untitled chat" : c.title, detail: c.working ? "Working" : ago(c.updated), live: c.working,
                  primary: first.kind == .chat && i == 0) {
            Circle().fill(c.working ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: z(6), height: z(6))
          } action: { dismiss(); Opener.open(target, in: .t3, chat: c) }
          .modifier(Arrive(on: arrived.v, index: i))
        }
        if target.chats.count > 8 {
          Text("\(target.chats.count - 8) more").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary)
            .padding(.horizontal, z(8)).padding(.vertical, z(3))
        }
        if !chats.isEmpty && !others.isEmpty { rule.padding(.vertical, z(4)) }
        ForEach(Array(others.enumerated()), id: \.element) { i, a in
          CardRow(title: label(a), detail: a.name, live: false, primary: a == first) {
            Image(systemName: a.symbol).font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
          } action: { dismiss(); Opener.open(target, in: a) }
          .modifier(Arrive(on: arrived.v, index: chats.count + i))
        }
      }
      .padding(.top, z(4))
    }
    .padding(z(6))
    .frame(minWidth: z(260), idealWidth: z(300), maxWidth: z(360), alignment: .leading)
    .onAppear {
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { arrived.v = true }
      else { withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { arrived.v = true } }
    }
  }

  private var rule: some View { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.horizontal, z(6)) }

  /// Where it was built: the app's own icon here, and only here, with its name in words.
  private var header: some View {
    HStack(spacing: z(9)) {
      Group {
        if !target.chats.isEmpty, let img = OpenApp.t3.icon { Image(nsImage: img).resizable().interpolation(.high).scaledToFit() }
        else {
          Image(systemName: target.session != nil ? "terminal" : "folder").font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(Color.primary.opacity(0.07)))
        }
      }
      .frame(width: z(28), height: z(28))
      VStack(alignment: .leading, spacing: z(1)) {
        Text(built).font(.system(size: Zoom.s * 13, weight: .semibold)).lineLimit(1)
        HStack(spacing: z(5)) {
          if target.working { Circle().fill(Color.accentColor).frame(width: z(6), height: z(6)) }
          Text(facts).font(.system(size: Zoom.s * 11.5)).foregroundStyle(target.working ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)).lineLimit(1).truncationMode(.middle)
        }
      }
      Spacer(minLength: 0)
    }
  }

  private var built: String {
    if !target.chats.isEmpty { return "Built in T3 Code" }
    if let s = target.session { return "Built with " + s.kind.title }
    return "Checked out on this Mac"
  }

  private var facts: String {
    if !target.chats.isEmpty {
      let n = target.chats.count == 1 ? "1 chat" : "\(target.chats.count) chats"
      return target.working ? "Working now · " + n : n + " · last touched " + agoWords(target.chats.map(\.updated).max() ?? .distantPast)
    }
    if let s = target.session {
      if s.live { return "Working now" }
      return s.title.isEmpty ? "Last touched " + agoWords(s.updated) : s.title
    }
    return target.place.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
  }

  private func label(_ a: OpenApp) -> String {
    switch a.kind {
    case .agent: return "Resume " + (target.session?.kind.title ?? AgentKind.onMac.first?.title ?? "the agent")
    case .folder: return "Open the folder"
    case .chat: return "Open the chat"
    }
  }
}

/// The open card's window, for the list and for every SwiftUI open button alike. It opens on the press itself, to
/// the right of the button, and only goes to the left when the screen has no room on the right. It springs out of
/// the button in a fifth of a second. A click anywhere else, Esc or a scroll closes it, and there is only ever one.
@MainActor
final class OpenCardPanel {
  static let shared = OpenCardPanel()
  private var panel: NSPanel?
  private weak var anchor: NSView?
  private var spot: CGRect = .zero          // the button, in its window
  private var target = OpenTarget()
  private var monitors: [Any] = []
  private var closed: (() -> Void)?
  /// Room for the card's shadow around it, inside the window.
  private let pad: CGFloat = 18

  /// A press on the button: the card opens at once, or closes if it is this button's card that is open.
  func toggle(_ view: NSView, rect: CGRect, target: OpenTarget, app: OpenApp, closed: (() -> Void)? = nil) {
    let at = view.convert(rect, to: nil)
    if panel != nil, anchor === view, self.target == target, spot == at { close(); return }
    close()
    anchor = view; spot = at; self.target = target; self.closed = closed
    show(view, at: at, app: app)
  }

  /// Lays a card out once, off screen, so the first press opens as fast as every other one.
  func warm() {
    _ = OpenApp.used; _ = OpenApp.t3.icon   // the apps on this Mac are looked up once, and that is the slow part
    let h = NSHostingView(rootView: OpenCardChrome(open: Box(true), right: Box(true), pad: pad) {
      OpenCard(target: OpenTarget(), first: .t3, others: []) {}
    })
    _ = h.fittingSize
  }

  func close() {
    monitors.forEach(NSEvent.removeMonitor); monitors = []
    NotificationCenter.default.removeObserver(self)
    if let p = panel {
      panel = nil
      p.parent?.removeChildWindow(p)
      NSAnimationContext.runAnimationGroup({ c in c.duration = 0.1; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }
    anchor = nil
    let c = closed; closed = nil; c?()
  }

  private func show(_ view: NSView, at: CGRect, app: OpenApp) {
    guard let window = view.window, let screen = window.screen ?? NSScreen.main else { return }
    let others = OpenApp.used.filter { $0.kind != .chat && target.can($0) }
    let b = window.convertToScreen(at)
    let room = screen.visibleFrame
    // Built once and measured as it is, to know whether it fits on the right.
    let open = Box(false), side = Box(true)
    let host = NSHostingView(rootView: OpenCardChrome(open: open, right: side, pad: pad) {
      OpenCard(target: self.target, first: app, others: others) { [weak self] in self?.close() }
    })
    let size = host.fittingSize
    host.sizingOptions = []
    let right = b.maxX + 6 + size.width - pad <= room.maxX
    side.v = right
    var x = right ? b.maxX + 6 - pad : b.minX - 6 - size.width + pad
    x = min(max(x, room.minX), room.maxX - size.width)
    let y = min(max(b.midY - size.height / 2, room.minY), room.maxY - size.height)
    let p = KeyPanel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
    p.contentView = host
    window.addChildWindow(p, ordered: .above)
    p.orderFront(nil)
    panel = p
    DispatchQueue.main.async {
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { open.v = true }
      else { withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) { open.v = true } }
    }

    // A click on the card's own button is left to toggle(), so the same press does not close and reopen it.
    monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
      guard let self, let p = self.panel else { return e }
      if e.window === p { return e }
      if e.window === self.anchor?.window, self.spot.contains(e.locationInWindow) { return e }
      self.close(); return e
    } as Any)
    monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] e in
      guard let self else { return e }
      if e.type == .keyDown, e.keyCode != 53 { return e }
      if e.type == .scrollWheel, e.window === self.panel { return e }
      self.close(); return e.type == .keyDown ? nil : e
    } as Any)
    if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.close() }) {
      monitors.append(g)
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    }
  }
}

/// A borderless panel whose buttons answer the first click.
private final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

/// The card's own glass, corner and shadow, and the way it comes out of the button: from its side, a little small
/// and clear, to full size.
private struct OpenCardChrome<C: View>: View {
  @ObservedObject var open: Box<Bool>
  @ObservedObject var right: Box<Bool>
  let pad: CGFloat
  @ViewBuilder let content: () -> C

  var body: some View {
    content()
      .background(PopGlass())
      .clipShape(RoundedRectangle(cornerRadius: z(14), style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
      .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
      .scaleEffect(open.v ? 1 : 0.92, anchor: right.v ? .leading : .trailing)
      .offset(x: open.v ? 0 : (right.v ? -8 : 8))
      .opacity(open.v ? 1 : 0)
      .padding(pad)
      .fixedSize()
  }
}

private struct PopGlass: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .popover; v.blendingMode = .behindWindow; v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Lines of the card come in one after the other, a few points up into place.
private struct Arrive: ViewModifier {
  let on: Bool
  let index: Int
  func body(content: Content) -> some View {
    content.opacity(on ? 1 : 0).offset(y: on ? 0 : z(5))
      .animation(.spring(response: 0.34, dampingFraction: 0.8).delay(Double(min(index, 8)) * 0.028), value: on)
  }
}

/// One line of the card: the whole width is the button, and it lights up under the pointer. The line a plain
/// press of the button opens keeps its arrow showing, so the card also teaches what the button does.
private struct CardRow<Mark: View>: View {
  let title: String
  let detail: String
  let live: Bool
  var primary = false
  @ViewBuilder let mark: () -> Mark
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      HStack(spacing: z(8)) {
        mark().frame(width: z(16))
        Text(title).font(.system(size: Zoom.s * 12.5, weight: .medium)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: z(10))
        Text(detail).font(.system(size: Zoom.s * 11, design: .rounded).monospacedDigit())
          .foregroundStyle(live ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)).lineLimit(1).fixedSize()
        Image(systemName: "arrow.up.forward").font(.system(size: Zoom.s * 9.5, weight: .bold))
          .foregroundStyle(h.v ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
          .opacity(h.v || primary ? 1 : 0).offset(x: h.v ? z(1) : 0, y: h.v ? z(-1) : 0)
      }
      .padding(.horizontal, z(8)).frame(height: z(30))
      .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(Color.primary.opacity(h.v ? 0.09 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(Press())
    .onHover { h.v = $0 }
    .animation(.easeOut(duration: 0.12), value: h.v)
  }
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
