// Every connection Perch makes and every permission it needs, in one place. Perch asks before it reaches out:
// a small card says what it is about to do and why, and only then does macOS show its own question, if it has
// one. The Connections page in Settings shows who or what is connected, how and since when, with one button each.
import AppKit
import SwiftUI

/// One connection or permission.
enum Access: String, CaseIterable, Identifiable {
  case github, ai, slack, links, folders, login, updates
  var id: String { rawValue }

  var name: String {
    switch self {
    case .github: return "GitHub"
    case .ai: return "AI"
    case .slack: return "Slack"
    case .links: return "Pull request links"
    case .folders: return "Project folders"
    case .login: return "Open at login"
    case .updates: return "Updates"
    }
  }
  var icon: String {
    switch self {
    case .github: return "arrow.triangle.pull"
    case .ai: return "sparkle"
    case .slack: return "paperplane.fill"
    case .links: return "link"
    case .folders: return "folder.fill"
    case .login: return "power"
    case .updates: return "arrow.down.circle.fill"
    }
  }
  var tint: Color {
    switch self {
    case .github: return Color(red: 0.30, green: 0.60, blue: 1.00)
    case .ai: return Color(red: 0.85, green: 0.47, blue: 0.34)
    case .slack: return Color(red: 0.98, green: 0.47, blue: 0.68)
    case .links: return Color(red: 0.36, green: 0.55, blue: 0.94)
    case .folders: return Color(red: 0.22, green: 0.76, blue: 0.82)
    case .login: return Color(red: 0.55, green: 0.55, blue: 0.60)
    case .updates: return Color(red: 0.37, green: 0.75, blue: 0.47)
    }
  }
}

/// The colored square a connection is drawn with, the way System Settings draws its parts.
struct AccessTile: View {
  var icon: String
  var tint: Color
  var size: CGFloat = 28
  init(access: Access, size: CGFloat = 28) { (icon, tint, self.size) = (access.icon, access.tint, size) }
  init(icon: String, tint: Color, size: CGFloat = 28) { (self.icon, self.tint, self.size) = (icon, tint, size) }
  var body: some View {
    Image(systemName: icon).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(tint.gradient))
  }
}

// MARK: - Asking

/// A small card in the middle of the screen that says what Perch is about to do, before it does it.
/// A yes is kept, so the same thing is asked once. "Not now" asks again next time.
@MainActor
enum Asking {
  private(set) static var panel: NSPanel?
  private static var answer: ((Bool) -> Void)?

  static func allowed(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: "allowed." + key) }
  static func forget(_ key: String) { UserDefaults.standard.removeObject(forKey: "allowed." + key) }

  /// Asks, and answers true for a yes. With `once`, a yes given before answers at once without the card.
  static func ask(_ access: Access, key: String? = nil, title: String, body: String, allow: String = "Allow", once: Bool = true) async -> Bool {
    await ask(tile: AccessTile(access: access, size: 40), key: key ?? access.rawValue, title: title, body: body, allow: allow, once: once)
  }

  /// The same card for a step that cannot be taken back: red, "Cancel", and asked every time.
  static func confirm(_ tile: AccessTile, title: String, body: String, action: String) async -> Bool {
    await ask(tile: tile, key: "", title: title, body: body, allow: action, cancel: "Cancel", once: false, destructive: true)
  }

  private static func ask(tile: AccessTile, key k: String, title: String, body: String, allow: String, cancel: String = "Not now",
                          once: Bool, destructive: Bool = false) async -> Bool {
    if once, allowed(k) { return true }
    // A test or a picture runs without anyone to answer: the card would wait for ever.
    if CommandLine.arguments.count > 1, !CommandLine.arguments.contains(where: { $0.hasPrefix("--ask") }) { return true }
    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      show(tile, title: title, body: body, allow: allow, cancel: cancel, destructive: destructive) { c.resume(returning: $0) }
    }
    if ok, once { UserDefaults.standard.set(true, forKey: "allowed." + k) }
    return ok
  }

  private static func show(_ tile: AccessTile, title: String, body: String, allow: String, cancel: String, destructive: Bool, done: @escaping (Bool) -> Void) {
    finish(false)  // only one card at a time: an older question counts as "Not now"
    answer = done
    present(AskCard(tile: tile, title: title, text: body, allow: allow, cancel: cancel, destructive: destructive) { finish($0) }, width: 340)
  }

  /// Any card of the same kind, for a question with more to it than yes or no. True when it was answered with its
  /// main button, which calls `Asking.finish(true)`. Esc and the other button are false.
  static func card<V: View>(_ view: V, width: CGFloat) async -> Bool {
    await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      finish(false)
      answer = { c.resume(returning: $0) }
      present(view, width: width)
    }
  }

  private static func present<V: View>(_ view: V, width: CGFloat) {
    let host = NSHostingView(rootView: view)
    let size = NSSize(width: width, height: ceil(host.fittingSize.height))
    host.sizingOptions = []
    let p = AskPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    p.isMovableByWindowBackground = true
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .floating
    p.isReleasedWhenClosed = false
    p.animationBehavior = .alertPanel
    for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
    p.contentView = host
    p.setContentSize(size)
    // Over the window it is about, a little above the middle, where the eye already is.
    let over = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.level == .normal && $0.frame.width > 400 }
    if let o = over, let v = o.screen?.visibleFrame {
      var f = p.frame
      f.origin.x = min(max(o.frame.midX - f.width / 2, v.minX), v.maxX - f.width)
      f.origin.y = min(max(o.frame.midY - f.height / 2 + min(o.frame.height * 0.1, 80), v.minY), v.maxY - f.height)
      p.setFrame(f, display: false)
    } else {
      p.center()
    }
    panel = p
    NSApp.activate(ignoringOtherApps: true)
    p.makeKeyAndOrderFront(nil)
    Feel.play(.step)
  }

  static func finish(_ ok: Bool) {
    guard let a = answer else { return }
    answer = nil
    panel?.orderOut(nil)
    panel = nil
    a(ok)
  }
}

/// The card's window. Esc is "Not now".
private final class AskPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { Asking.finish(false) }
}

private struct AskCard: View {
  let tile: AccessTile
  let title: String
  let text: String
  let allow: String
  let cancel: String
  let destructive: Bool
  let answer: (Bool) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 46, height: 46)
        HStack(spacing: 4) { ForEach(0..<3) { _ in Circle().fill(Color.primary.opacity(0.25)).frame(width: 4, height: 4) } }
        tile.padding(3)
      }
      .padding(.top, 26)
      Text(title).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 16)
      Text(text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
      HStack(spacing: 8) {
        Button { answer(false) } label: { Text(cancel).frame(maxWidth: .infinity) }
          .keyboardShortcut(destructive ? .defaultAction : .cancelAction)
        // A step that cannot be undone is never the button Return presses.
        Button { answer(true) } label: { Text(allow).fontWeight(.semibold).frame(maxWidth: .infinity) }
          .keyboardShortcut(destructive ? nil : .defaultAction).buttonStyle(.borderedProminent).tint(destructive ? .red : .accentColor)
      }
      .controlSize(.large).padding(.top, 22).padding(.bottom, 18)
    }
    .padding(.horizontal, 22)
    .frame(width: 340)
    .background(WindowGlass())
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
  }
}

// MARK: - Folders macOS guards

enum Guarded {
  /// The folders macOS asks about before an app may look inside: Desktop, Documents, Downloads and other disks.
  static func area(of path: String) -> String? {
    let home = NSHomeDirectory()
    for (dir, name) in [("/Desktop", "Desktop"), ("/Documents", "Documents"), ("/Downloads", "Downloads")]
    where path == home + dir || path.hasPrefix(home + dir + "/") { return name }
    if path.hasPrefix("/Volumes/") { return "the disk " + (path.split(separator: "/").dropFirst().first.map(String.init) ?? "") }
    return nil
  }

  /// Says why, then looks inside each folder once, so macOS asks its own question now, while you are here,
  /// and not later in the middle of a run.
  @MainActor static func ask(for folders: [String]) async {
    let areas = Array(Set(folders.compactMap(area))).sorted()
    guard !areas.isEmpty else { return }
    let key = "folders." + areas.joined(separator: ",")
    let list = areas.count == 1 ? areas[0] : areas.dropLast().joined(separator: ", ") + " and " + areas.last!
    guard await Asking.ask(.folders, key: key, title: "Let Perch look in \(list)?",
                        body: "Your project lives there. Perch only reads its branch and starts its dev server. macOS asks you once.",
                        allow: "Continue") else { return }
    for f in folders where area(of: f) != nil { _ = try? FileManager.default.contentsOfDirectory(atPath: f) }
  }
}

// MARK: - Since when

/// When Perch made a connection. Only what Perch itself did has a date: a sign-in made somewhere else has none,
/// and the page then says nothing rather than guess.
enum Since {
  static func mark(_ key: String) { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "since." + key) }
  static func clear(_ key: String) { UserDefaults.standard.removeObject(forKey: "since." + key) }
  static func words(_ key: String) -> String? {
    let t = UserDefaults.standard.double(forKey: "since." + key)
    return t > 0 ? "since " + fmt.string(from: Date(timeIntervalSince1970: t)) : nil
  }
  private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d MMM"; return f }()
}

// MARK: - GitHub accounts

/// A GitHub account the GitHub tool on this Mac is signed in to. One of them is the active one.
struct GitHubAccount: Equatable, Identifiable {
  var name: String
  var active: Bool
  var keychain: Bool
  var id: String { name }

  /// Every account signed in on this Mac, the active one first.
  static func all() async -> [GitHubAccount] {
    var out: [GitHubAccount] = []
    let j = await run(Config.gh, ["auth", "status", "--hostname", "github.com", "--json", "hosts"], timeout: 20)
    if let d = j.out.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let hosts = o["hosts"] as? [String: Any], let list = hosts["github.com"] as? [[String: Any]] {
      for a in list where a["state"] as? String != "error" {
        guard let n = a["login"] as? String, !n.isEmpty else { continue }
        out.append(GitHubAccount(name: n, active: a["active"] as? Bool ?? false, keychain: a["tokenSource"] as? String == "keyring"))
      }
    } else {
      // An older GitHub tool has no JSON here: read the words it prints.
      let t = await run(Config.gh, ["auth", "status", "--hostname", "github.com"], timeout: 20, mergeErr: true)
      out = parse(t.out)
    }
    return out.sorted { $0.active && !$1.active }
  }

  static func parse(_ text: String) -> [GitHubAccount] {
    var out: [GitHubAccount] = []
    for line in text.split(separator: "\n").map(String.init) {
      if let r = line.range(of: #"Logged in to github\.com account (\S+)"#, options: .regularExpression) {
        let name = String(line[r]).split(separator: " ").last.map(String.init) ?? ""
        out.append(GitHubAccount(name: name, active: false, keychain: line.contains("keyring")))
      } else if line.contains("Active account: true"), !out.isEmpty {
        out[out.count - 1].active = true
      }
    }
    // The oldest versions hold one account and do not say "active".
    if out.count == 1 { out[0].active = true }
    return out
  }
}

// MARK: - The Connections page

@MainActor
final class Connections: ObservableObject {
  /// Where one connection stands: who or what is connected, how, and since when. `action` is its one button.
  struct Row { var who: String; var how = ""; var since: String? = nil; var state: State; var action: String? = nil }
  enum State { case on, off, warn, checking }

  @Published var rows: [Access: Row] = [:]
  @Published var accounts: [GitHubAccount] = []
  let onboard = Onboard()
  /// Told after a change here, so the rest of Settings shows it too and its Save does not undo it.
  var changed: () -> Void = {}
  var active: String { accounts.first(where: \.active)?.name ?? "" }

  func load() {
    if demo { loadDemo(); return }
    for a in Access.allCases where rows[a] == nil { rows[a] = Row(who: "Checking", state: .checking) }
    rows[.ai] = ai(); rows[.links] = links(); rows[.folders] = folders()
    rows[.updates] = Row(who: "Version \(Updater.current)", how: "installs new versions on its own", state: .on, action: "Options")
    Task { await loadGitHub() }
    Task { rows[.slack] = await slack() }
    Task { rows[.login] = await login() }
    Task { await BuildWay.shared.refresh() }
  }

  private func loadDemo() {
    accounts = [GitHubAccount(name: "you", active: true, keychain: true), GitHubAccount(name: "you-at-work", active: false, keychain: true)]
    rows = [.github: Row(who: "you", how: "GitHub tool, Keychain", since: "since 3 Dec", state: .on),
            .slack: Row(who: "Not connected", state: .off, action: "Connect"),
            .ai: Row(who: "Claude", how: "your own sign-in", state: .on, action: "Turn off"),
            .links: Row(who: "Off", how: "links open in your browser", state: .off, action: "Turn on"),
            .folders: Row(who: "2 folders", state: .on, action: "Manage"),
            .login: Row(who: "On", state: .on, action: "Turn off"),
            .updates: Row(who: "Version \(Updater.current)", how: "installs new versions on its own", state: .on, action: "Options")]
  }

  private func loadGitHub() async {
    guard Tools.has(Config.gh) else {
      accounts = []
      rows[.github] = Row(who: "Needs the GitHub tool", how: "a small free tool from GitHub", state: .warn, action: "Install")
      return
    }
    accounts = await GitHubAccount.all()
    guard let a = accounts.first(where: \.active) else {
      rows[.github] = Row(who: "Not connected", state: .off, action: "Connect")
      return
    }
    rows[.github] = Row(who: a.name, how: a.keychain ? "GitHub tool, Keychain" : "GitHub tool", since: Since.words("github." + a.name), state: .on)
  }

  private func ai() -> Row {
    guard let a = Assistant.current else { return Row(who: "Off", how: "Perch uses GitHub's own review state", state: .off, action: "Choose") }
    return Row(who: "\(a.name) on \(a.model)", how: "your own sign-in", state: .on, action: "Turn off")
  }

  private func slack() async -> Row {
    let token = Secret.get("slack-token") ?? ""
    guard !token.isEmpty, Slack.channel != nil else { return Row(who: "Not connected", state: .off, action: "Connect") }
    var req = URLRequest(url: URL(string: "https://slack.com/api/auth.test")!, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return Row(who: "Slack did not answer", how: "Perch tries again when you send", state: .warn, action: "Disconnect")
    }
    if j["ok"] as? Bool == true {
      return Row(who: "\(j["user"] as? String ?? "you") in \(j["team"] as? String ?? "your workspace")", how: "your own token",
                 since: Since.words("slack"), state: .on, action: "Disconnect")
    }
    return Row(who: "The token stopped working", state: .warn, action: "Fix")
  }

  private func links() -> Row {
    let browser = Links.browser.map { $0.deletingPathExtension().lastPathComponent } ?? "your browser"
    if Links.wanted && Links.active { return Row(who: "On", how: "other links go to \(browser)", state: .on, action: "Turn off") }
    return Row(who: "Off", how: "links open in \(browser)", state: .off, action: "Turn on")
  }

  private func folders() -> Row {
    let all = Projects.load().map(\.folder)
    guard !all.isEmpty else { return Row(who: "None yet", state: .off, action: "Add") }
    let guarded = all.filter { Guarded.area(of: $0) != nil }
    let areas = Array(Set(guarded.compactMap(Guarded.area))).sorted()
    // A folder macOS guards is only looked into once you said yes, so this page never sets off its question.
    if !guarded.isEmpty, !Asking.allowed("folders." + areas.joined(separator: ",")) {
      return Row(who: "Needs your OK", how: "\(guarded.count == 1 ? "one folder is" : "\(guarded.count) folders are") in \(areas.joined(separator: ", "))", state: .warn, action: "Allow")
    }
    let missing = all.filter { !FileManager.default.fileExists(atPath: $0) }
    if !missing.isEmpty { return Row(who: missing.count == 1 ? "A folder is gone" : "\(missing.count) folders are gone", how: "moved or deleted", state: .warn, action: "Fix") }
    return Row(who: all.count == 1 ? "1 folder" : "\(all.count) folders", state: .on, action: "Manage")
  }

  private func login() async -> Row {
    guard LoginItem.isOn else { return Row(who: "Off", state: .off, action: "Turn on") }
    // The file can be there while Login Items in System Settings has it switched off.
    let r = await run("/bin/launchctl", ["print", "gui/\(getuid())/\(LoginItem.label)"], timeout: 5)
    return r.ok ? Row(who: "On", state: .on, action: "Turn off")
                : Row(who: "Switched off in System Settings", state: .warn, action: "Open")
  }

  // MARK: GitHub

  /// Signs in, or adds one more account. The card shows the code and waits. You copy it and open GitHub yourself.
  func connectGitHub() {
    Task {
      let before = Set(accounts.map(\.name)), was = active
      if !Tools.has(Config.gh) {
        rows[.github] = Row(who: "Getting the GitHub tool", state: .checking)
        guard await Onboard.fetchCLI() else {
          rows[.github] = Row(who: "The download did not work", how: "check the connection", state: .warn, action: "Install")
          return
        }
        Config.gh = Tools.find("gh")
      }
      onboard.signIn()
      _ = await Asking.card(SignInCard(m: onboard, adding: !before.isEmpty), width: 400)
      onboard.cancelSignIn()
      await loadGitHub()
      let now = active
      if !now.isEmpty, now != was || !before.contains(now) {
        if !before.contains(now) { Since.mark("github." + now); await loadGitHub() }
        Feel.play(.approved); announce()
      }
    }
  }

  /// Makes another account on this Mac the active one. No sign-out, no browser.
  func switchTo(_ name: String) {
    guard name != active else { return }
    for i in accounts.indices { accounts[i].active = accounts[i].name == name }
    rows[.github] = Row(who: name, how: "GitHub tool", since: Since.words("github." + name), state: .on)
    Feel.play(.step)
    Task {
      _ = await run(Config.gh, ["auth", "switch", "--hostname", "github.com", "--user", name], timeout: 20)
      await loadGitHub(); announce()
    }
  }

  func signOut() {
    let name = active
    guard !name.isEmpty else { return }
    Task {
      let rest = accounts.filter { $0.name != name }.map(\.name)
      guard await Asking.confirm(AccessTile(access: .github, size: 40), title: "Sign \(name) out?",
                                 body: "Every app that uses the GitHub tool on this Mac loses this account. " + (rest.isEmpty ? "Perch is empty until you connect again." : "Perch goes on as \(rest[0])."),
                                 action: "Sign out") else { return }
      // The page answers at once. The tool catches up behind it.
      accounts.removeAll { $0.name == name }
      if let i = accounts.indices.first { accounts[i].active = true }
      rows[.github] = rest.isEmpty ? Row(who: "Not connected", state: .off, action: "Connect") : Row(who: rest[0], how: "GitHub tool", state: .on)
      Feel.play(.step)
      _ = await run(Config.gh, ["auth", "logout", "--hostname", "github.com", "--user", name], timeout: 20)
      Since.clear("github." + name)
      await loadGitHub(); announce()
    }
  }

  private func announce() { changed(); NotificationCenter.default.post(name: .accountChanged, object: nil) }

  // MARK: The one button of every other row

  func act(_ a: Access, go: @escaping (SetupView.Tab) -> Void) {
    let verb = rows[a]?.action ?? ""
    // Turning something off is one click, done at once. Only what deletes or signs out asks first.
    func off(_ work: () -> Void) { work(); Feel.play(.step); changed(); load() }
    switch (a, verb) {
    case (.github, _): connectGitHub()
    case (.ai, "Turn off"): off { Assistant.choose(nil) }
    case (.ai, _): go(.ai)
    case (.slack, "Disconnect"):
      Task {
        guard await Asking.confirm(AccessTile(access: .slack, size: 40), title: "Disconnect Slack?",
                                   body: "Perch deletes its Slack token from this Mac and stops posting. You can paste a new one any time.",
                                   action: "Disconnect") else { return }
        off {
          Secret.save("slack-token", "")
          Since.clear("slack")
          UserDefaults.standard.removeObject(forKey: "slackChannel")
          for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("allowed.slack.") { UserDefaults.standard.removeObject(forKey: k) }
        }
      }
    case (.slack, _): go(.slack)
    case (.links, "Turn off"): off { Links.wanted = false; Links.giveBack() }
    case (.links, _):
      let browser = Links.browser.map { $0.deletingPathExtension().lastPathComponent } ?? "your browser"
      Task {
        guard await Asking.ask(.links, title: "Open pull request links in Perch?",
                               body: "Perch keeps GitHub pull request links. Every other link goes straight to \(browser). macOS asks you to confirm.",
                               allow: "Continue", once: false) else { return }
        off { Links.wanted = true; Links.take() }
      }
    case (.folders, "Allow"): Task { await Guarded.ask(for: Projects.load().map(\.folder)); load() }
    case (.folders, _): go(.runs)
    case (.login, "Turn off"): off { LoginItem.set(false) }
    case (.login, "Open"): NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    case (.login, _):
      Task {
        guard await Asking.ask(.login, title: "Open Perch when you log in?",
                               body: "It waits in the menu bar from the moment your Mac starts.", allow: "Turn on", once: false) else { return }
        off { LoginItem.set(true) }
      }
    case (.updates, _): go(.general)
    }
  }
}

extension Notification.Name { static let accountChanged = Notification.Name("perch.accountChanged") }

/// The Connections page. Three groups, one kind of row: what it is, who or what is connected and since when,
/// and one button. Green means connected, a ring means not, amber means it needs you.
struct ConnectionsBody: View {
  @StateObject private var model = Connections()
  @ObservedObject private var way = BuildWay.shared
  let go: (SetupView.Tab) -> Void
  var changed: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: z(22)) {
      group("Accounts") { access(.github); rule; access(.slack) }
      group("Agents") {
        agents
        rule
        line(lead: AccessTile(icon: "arrow.uturn.backward", tint: Color(red: 0.94, green: 0.73, blue: 0.24), size: z(30)), name: "Send reviews back",
             who: way.back ? "On" : "Off", how: "to the agent that wrote the pull request", since: nil, state: way.back ? .on : .off) {
          Toggle("", isOn: Binding(get: { way.back }, set: { way.setBack($0); changed() })).labelsHidden().toggleStyle(.switch)
        }
        rule
        access(.ai)
      } foot: {
        HStack(spacing: z(7)) {
          Text("Works in")
          ForEach([Mark.t3, .orca, .terminal], id: \.self) { m in MarkView(mark: m, size: z(15)).foregroundStyle(Color.primary.opacity(0.75)).help(m.name) }
          Text("and any app that runs these agents. No app to connect.")
        }
      }
      group("This Mac") { access(.links); rule; access(.folders); rule; access(.login); rule; access(.updates) }
    }
    .onAppear { model.changed = changed; model.load() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.load() }
  }

  private var rule: some View { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.leading, z(58)) }

  private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
    group(title, content, foot: { EmptyView() })
  }

  private func group<C: View, F: View>(_ title: String, @ViewBuilder _ content: () -> C, @ViewBuilder foot: () -> F) -> some View {
    VStack(alignment: .leading, spacing: z(8)) {
      Text(title).font(.system(size: Zoom.s * 13, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, z(4))
      VStack(spacing: 0, content: content)
        .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      foot().font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).padding(.horizontal, z(4))
    }
  }

  @ViewBuilder private func lead(_ a: Access) -> some View {
    switch a {
    case .github: MarkView(mark: .github, size: z(30), tile: .primary)
    case .slack: MarkView(mark: .slack, size: z(30), tile: a.tint)
    default: AccessTile(access: a, size: z(30))
    }
  }

  private func access(_ a: Access) -> some View {
    let r = model.rows[a] ?? Connections.Row(who: "Checking", state: .checking)
    return line(lead: lead(a), name: a.name, who: r.who, how: r.how, since: r.since, state: r.state) {
      if a == .github, r.state == .on {
        Menu("Account") {
          ForEach(model.accounts.filter { !$0.active }) { o in Button("Switch to \(o.name)") { model.switchTo(o.name) } }
          Button("Add another account") { model.connectGitHub() }
          Divider()
          Button("Sign out \(model.active)", role: .destructive) { model.signOut() }
        }
        .fixedSize()
      } else if let act = r.action {
        if act == "Connect" || act == "Install" { Button(act) { model.act(a, go: go) }.buttonStyle(.borderedProminent).fixedSize() }
        else { Button(act) { model.act(a, go: go) }.fixedSize() }
      }
    }
  }

  /// The coding agents on this Mac. Connected means Perch's check is among the agent's own tools.
  @ViewBuilder private var agents: some View {
    if way.known, way.kinds.isEmpty {
      Text("No coding agent on this Mac yet.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(z(14))
    }
    ForEach(Array(way.kinds.enumerated()), id: \.element) { i, k in
      let link = way.agents[k], can = way.supported.contains(k)
      line(lead: AgentGlyph(kind: k, size: z(30)), name: k.title,
           who: !can ? "Ready" : link == .on ? "Connected" : link == .failed ? "That did not work" : link == .off ? "Not connected" : "Checking",
           how: !can ? "gets the check in sessions Perch starts" : link == .on ? "Perch's check is in its tools" : "",
           since: link == .on ? Since.words("agent." + k.rawValue) : nil,
           state: !can || link == .on ? .on : link == .failed ? .warn : link == .off ? .off : .checking) {
        if can {
          switch link {
          case .on: Button("Disconnect") { Task { await way.disconnect(k) } }.fixedSize()
          case .off, .failed: Button(link == .failed ? "Try again" : "Connect") { Task { await way.connect(k) } }.buttonStyle(.borderedProminent).fixedSize()
          default: EmptyView()
          }
        }
      }
      if i < way.kinds.count - 1 { rule }
    }
  }

  private func line<L: View, T: View>(lead: L, name: String, who: String, how: String, since: String?, state: Connections.State,
                                      @ViewBuilder trailing: () -> T) -> some View {
    let rest = [how, since ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    return HStack(spacing: z(14)) {
      lead
      VStack(alignment: .leading, spacing: z(3)) {
        Text(name).font(.system(size: Zoom.s * 14, weight: .semibold))
        HStack(spacing: z(6)) {
          dot(state)
          (Text(who).foregroundStyle(Color.primary.opacity(state == .off ? 0.55 : 0.85)) + Text(rest.isEmpty ? "" : " · " + rest).foregroundStyle(.secondary))
            .font(.system(size: Zoom.s * 12.5)).lineLimit(1)
        }
      }
      Spacer(minLength: z(12))
      trailing().controlSize(.regular)
    }
    .padding(.horizontal, z(14)).frame(minHeight: z(58))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func dot(_ s: Connections.State) -> some View {
    switch s {
    case .checking: ProgressView().controlSize(.mini).frame(width: z(8), height: z(8))
    case .on: Circle().fill(Status.approved.color).frame(width: z(8), height: z(8))
    case .warn: Circle().fill(Status.waiting.color).frame(width: z(8), height: z(8))
    case .off: Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1.5).frame(width: z(8), height: z(8))
    }
  }
}

// MARK: - Signing in to GitHub

/// The one-time code, always on screen, with the two things you do with it as buttons: copy it, open GitHub.
/// Nothing is copied and no page opens until you press.
struct SignInCode: View {
  @ObservedObject var m: Onboard
  @StateObject private var copied = Box(false)
  static let page = "https://github.com/login/device"

  var body: some View {
    let chars = Array(m.code.isEmpty ? "    -    " : m.code)
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 5) {
        ForEach(Array(chars.enumerated()), id: \.offset) { _, c in
          if c == "-" {
            Capsule().fill(Color.primary.opacity(0.3)).frame(width: 8, height: 2).padding(.horizontal, 2)
          } else {
            Text(String(c)).font(.system(size: 22, weight: .bold, design: .monospaced))
              .frame(width: 32, height: 42)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
          }
        }
      }
      .textSelection(.enabled)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(m.code.isEmpty ? "Getting your code" : "Your code: \(m.code)")
      HStack(spacing: 8) {
        step(1)
        Button { m.copyCode(); copied.v = true } label: {
          Label(copied.v ? "Copied" : "Copy code", systemImage: copied.v ? "checkmark" : "doc.on.doc")
        }
        step(2).padding(.leading, 6)
        Button { openLink(Self.page) } label: { Label("Open GitHub", systemImage: "arrow.up.right") }
          .buttonStyle(.borderedProminent)
      }
      .disabled(m.code.isEmpty)
      HStack(spacing: 8) {
        step(3)
        Text("Paste it there and approve.").font(.system(size: 13))
      }
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(m.busy.isEmpty ? "Waiting for GitHub" : m.busy).font(.system(size: 12)).foregroundStyle(.secondary)
      }
    }
    .onReceive(m.$code) { _ in copied.v = false }
  }

  private func step(_ n: Int) -> some View {
    Text("\(n)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
      .frame(width: 20, height: 20).background(Circle().fill(Color.primary.opacity(0.08)))
  }
}

/// The sign-in as a card over Settings. It closes when GitHub answers, or on Cancel.
struct SignInCard: View {
  @ObservedObject var m: Onboard
  var adding = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        MarkView(mark: .github, size: 40, tile: .primary)
        VStack(alignment: .leading, spacing: 2) {
          Text(adding ? "Add a GitHub account" : "Connect GitHub").font(.system(size: 16, weight: .semibold))
          Text(adding ? "GitHub adds the account that is signed in in your browser." : "Enter this code on GitHub's page.")
            .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      SignInCode(m: m).padding(.top, 20)
      HStack { Spacer(); Button("Cancel") { Asking.finish(false) }.keyboardShortcut(.cancelAction) }
        .controlSize(.large).padding(.top, 18)
    }
    .padding(22)
    .frame(width: 400)
    .background(WindowGlass())
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
    .onReceive(m.$signingIn.dropFirst()) { on in if !on { Asking.finish(true) } }
  }
}

// MARK: - Uninstalling

/// Takes Perch off this Mac in one step: what it switched on goes back the way it was, what it kept is deleted,
/// and the app goes to the Trash. Your code, your repositories and the GitHub sign-in stay.
@MainActor
enum Uninstall {
  static let tile = AccessTile(icon: "trash.fill", tint: Color(red: 0.92, green: 0.30, blue: 0.27), size: 40)

  static func start() {
    Task {
      let browser = Links.browser.map { $0.deletingPathExtension().lastPathComponent } ?? "your browser"
      let links = Links.active ? ", gives links back to \(browser)" : ""
      guard await Asking.confirm(tile, title: "Uninstall Perch?",
                                 body: "Perch turns off open at login\(links), deletes its settings and notes, and moves itself to the Trash. Your code and your GitHub sign-in stay.",
                                 action: "Uninstall") else { return }
      await run()
    }
  }

  private static func run() async {
    let fm = FileManager.default
    let id = Bundle.main.bundleIdentifier ?? "dev.perch.Perch"
    let lib = NSHomeDirectory() + "/Library"
    // macOS asks to confirm the browser change, so wait for that answer before Perch goes away.
    if Links.active, let b = Links.browser {
      for scheme in ["https", "http"] {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
          NSWorkspace.shared.setDefaultApplication(at: b, toOpenURLsWithScheme: scheme) { _ in c.resume() }
        }
      }
    }
    LoginItem.set(false)
    let paths = [Config.supportDir.path, "\(lib)/Caches/\(id)", "\(lib)/HTTPStorages/\(id)", "\(lib)/WebKit/\(id)",
                 "\(lib)/Saved Application State/\(id).savedState"]
    for p in paths { try? fm.removeItem(atPath: p) }
    UserDefaults.standard.removePersistentDomain(forName: id)
    let app = Bundle.main.bundleURL
    if app.pathExtension == "app" { _ = try? await NSWorkspace.shared.recycle([app]) }
    // Whatever the app writes on its way out is swept once it has quit, and launchd forgets it last.
    let sweep = Process()
    sweep.executableURL = URL(fileURLWithPath: "/bin/sh")
    sweep.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; defaults delete "$2" 2>/dev/null; uid=$3; label=$4; shift 4; rm -rf "$@"; launchctl bootout "gui/$uid/$label" 2>/dev/null; true"#,
                       "sweep", String(getpid()), id, String(getuid()), LoginItem.label] + paths
    try? sweep.run()
    Feel.play(.sent)
    NSApp.terminate(nil)
  }
}

/// The last row of General: quiet until it is wanted.
struct UninstallRow: View {
  var body: some View {
    HStack(spacing: z(14)) {
      VStack(alignment: .leading, spacing: z(2)) {
        Text("Uninstall Perch").font(.system(size: Zoom.s * 14, weight: .semibold))
        Text("Removes Perch and everything it keeps on this Mac.").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary)
      }
      Spacer(minLength: z(12))
      Button("Uninstall", role: .destructive) { Uninstall.start() }.fixedSize()
    }
    .padding(.horizontal, z(14)).padding(.vertical, z(12))
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
    .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
  }
}
