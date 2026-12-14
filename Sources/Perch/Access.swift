// Every connection Perch makes and every permission it needs, in one place. Perch asks before it reaches out:
// a small card says what it is about to do and why, and only then does macOS show its own question, if it has
// one. The Connections page in Settings shows who or what is connected, how and since when, with one button each.
import AppKit
import SwiftUI

/// One connection or permission.
enum Access: String, CaseIterable, Identifiable {
  case github, ai, slack, folders, login, updates
  var id: String { rawValue }

  var name: String {
    switch self {
    case .github: return "GitHub"
    case .ai: return "AI"
    case .slack: return "Slack"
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

extension Notification.Name {
  /// Slack was connected or disconnected, so what shows its channel reads it again.
  static let slackChanged = Notification.Name("perch.slackChanged")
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
  /// With `stays`, the card stays on screen while you work in another app, for steps you take in the browser.
  static func card<V: View>(_ view: V, width: CGFloat, stays: Bool = false) async -> Bool {
    await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      finish(false)
      answer = { c.resume(returning: $0) }
      present(view, width: width)
      if stays { panel?.hidesOnDeactivate = false }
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

  /// The open card grows or shrinks to what it shows now, its top edge where it was.
  static func refit() {
    DispatchQueue.main.async {
      // The card's view keeps no size of its own while it is shown, so it is measured with its size turned on.
      guard let p = panel, let v = p.contentView as? Measured else { return }
      let h = v.measure()
      guard h > 60, abs(h - p.frame.height) > 1 else { return }
      var f = p.frame
      f.origin.y += f.height - h; f.size.height = h
      p.setFrame(f, display: true, animate: true)
    }
  }

  static func finish(_ ok: Bool) {
    guard let a = answer else { return }
    answer = nil
    panel?.orderOut(nil)
    panel = nil
    a(ok)
  }
}

/// A hosting view that can say how tall its content wants to be now.
@MainActor protocol Measured { func measure() -> CGFloat }
extension NSHostingView: Measured {
  func measure() -> CGFloat {
    let was = sizingOptions
    sizingOptions = [.intrinsicContentSize]
    defer { sizingOptions = was }
    return ceil(fittingSize.height)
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
  /// Where one connection stands: who or what is connected, how, and since when. `on` is its switch.
  struct Row { var who: String; var how = ""; var since: String? = nil; var state: State; var on = false }
  enum State { case on, off, warn, checking }

  @Published var rows: [Access: Row] = [:]
  @Published var accounts: [GitHubAccount] = []
  /// The row whose details are open under it. One at a time.
  @Published var open: Access?
  let onboard = Onboard()
  /// Told after a change here, so the rest of Settings shows it too and its Save does not undo it.
  var changed: () -> Void = {}
  var active: String { accounts.first(where: \.active)?.name ?? "" }
  /// True while a sign-in, a switch or a sign-out is under way. A second one waits its turn by not starting.
  private var githubRead = LatestRead()
  private var changing = false { didSet { if changing { githubRead.invalidate() } } }
  private var checks: [Access: Task<Void, Never>] = [:]

  private func check(_ access: Access, read: @escaping () async -> Row) {
    checks[access]?.cancel()
    checks[access] = Task {
      let row = await read()
      guard !Task.isCancelled else { return }
      rows[access] = row
      checks[access] = nil
    }
  }

  func load() {
    if demo { loadDemo(); return }
    for a in Access.allCases where rows[a] == nil { rows[a] = Row(who: "Checking", state: .checking) }
    rows[.ai] = ai(); rows[.folders] = folders()
    rows[.updates] = Row(who: "Version \(Updater.current)", how: "new versions install on their own", state: .on, on: true)
    Task { if !changing { await loadGitHub() } }
    check(.slack, read: slack)
    check(.login, read: login)
    Task { await BuildWay.shared.refresh() }
  }

  private func loadDemo() {
    accounts = [GitHubAccount(name: "you", active: true, keychain: true), GitHubAccount(name: "you-at-work", active: false, keychain: true)]
    rows = [.github: Row(who: "you", how: "GitHub tool, Keychain", since: "since 3 Dec", state: .on, on: true),
            .slack: Row(who: "Off", how: "your own Slack account", state: .off),
            .ai: Row(who: "Claude Code on Claude Haiku", how: "your own sign-in", state: .on, on: true),
            .folders: Row(who: "2 folders", how: "for local runs", state: .on, on: true),
            .login: Row(who: "On", state: .on, on: true),
            .updates: Row(who: "Version \(Updater.current)", how: "new versions install on their own", state: .on, on: true)]
    if let o = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > o + 1 { open = Access(rawValue: CommandLine.arguments[o + 1]) }
  }

  private func loadGitHub() async {
    let ticket = githubRead.begin()
    guard Tools.has(Config.gh) else {
      accounts = []
      rows[.github] = Row(who: "Off", how: "reads your pull requests", state: .off)
      return
    }
    let result = await GitHubAccount.all()
    guard githubRead.owns(ticket) else { return }
    accounts = result
    guard let a = accounts.first(where: \.active) else {
      rows[.github] = Row(who: "Off", how: "reads your pull requests", state: .off)
      return
    }
    rows[.github] = Row(who: a.name, how: a.keychain ? "GitHub tool, Keychain" : "GitHub tool", since: Since.words("github." + a.name), state: .on, on: true)
  }

  private func ai() -> Row {
    guard let a = Assistant.current else { return Row(who: "Off", how: "reads reviews and names pull requests", state: .off) }
    return Row(who: "\(a.name) on \(a.model)", how: "your own sign-in", state: .on, on: true)
  }

  private func slack() async -> Row {
    let token = Secret.get("slack-token") ?? ""
    guard !token.isEmpty else { return Row(who: "Off", how: "your own Slack account", state: .off) }
    var req = URLRequest(url: URL(string: "https://slack.com/api/auth.test")!, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return Row(who: "Slack did not answer", how: "Perch tries again later", state: .warn, on: true)
    }
    if j["ok"] as? Bool == true {
      return Row(who: "\(j["user"] as? String ?? "you") in \(j["team"] as? String ?? "your workspace")", how: "your own token",
                 since: Since.words("slack"), state: .on, on: true)
    }
    return Row(who: "The token stopped working", how: "connect again", state: .warn, on: true)
  }

  private func folders() -> Row {
    let all = Projects.load().map(\.folder)
    guard !all.isEmpty else { return Row(who: "None yet", how: "for local runs", state: .off) }
    let guarded = all.filter { Guarded.area(of: $0) != nil }
    let areas = Array(Set(guarded.compactMap(Guarded.area))).sorted()
    // A folder macOS guards is only looked into once you said yes, so this page never sets off its question.
    if !guarded.isEmpty, !Asking.allowed("folders." + areas.joined(separator: ",")) {
      return Row(who: "Needs your OK", how: "\(guarded.count == 1 ? "one folder is" : "\(guarded.count) folders are") in \(areas.joined(separator: ", "))", state: .warn)
    }
    let missing = all.filter { !FileManager.default.fileExists(atPath: $0) }
    if !missing.isEmpty { return Row(who: missing.count == 1 ? "A folder is gone" : "\(missing.count) folders are gone", how: "moved or deleted", state: .warn) }
    return Row(who: all.count == 1 ? "1 folder" : "\(all.count) folders", how: "for local runs", state: .on, on: true)
  }

  private func login() async -> Row {
    guard LoginItem.isOn else { return Row(who: "Off", state: .off) }
    // The file can be there while Login Items in System Settings has it switched off.
    let r = await run("/bin/launchctl", ["print", "gui/\(getuid())/\(LoginItem.label)"], timeout: 5)
    return r.ok ? Row(who: "On", state: .on, on: true) : Row(who: "Switched off in System Settings", state: .warn)
  }

  // MARK: GitHub

  /// Signs in, or adds one more account. The card shows the code and waits. You copy it and open GitHub yourself.
  func connectGitHub() {
    guard !changing else { return }
    changing = true
    Task {
      defer { changing = false }
      let before = Set(accounts.map(\.name)), was = active
      if !Tools.has(Config.gh) {
        rows[.github] = Row(who: "Getting the GitHub tool", state: .checking)
        guard await Onboard.fetchCLI() else {
          rows[.github] = Row(who: "The download did not work", how: "check the connection", state: .warn)
          return
        }
        Config.gh = Tools.find("gh")
      }
      onboard.signIn()
      guard onboard.signingIn else { await loadGitHub(); return }
      _ = await Asking.card(SignInCard(m: onboard, adding: !before.isEmpty), width: 400)
      onboard.cancelSignIn()
      await loadGitHub()
      let now = active
      if !now.isEmpty, now != was || !before.contains(now) {
        if !before.contains(now) { Since.mark("github." + now); await loadGitHub() }
        Feel.play(.approved); await announce()
      }
    }
  }

  /// Makes another account on this Mac the active one. No sign-out, no browser.
  func switchTo(_ name: String) {
    guard name != active, !changing else { return }
    changing = true
    for i in accounts.indices { accounts[i].active = accounts[i].name == name }
    rows[.github] = Row(who: name, how: "GitHub tool", since: Since.words("github." + name), state: .on, on: true)
    Feel.play(.step)
    Task {
      _ = await run(Config.gh, ["auth", "switch", "--hostname", "github.com", "--user", name], timeout: 20)
      await loadGitHub(); await announce(); changing = false
    }
  }

  func signOut(_ name: String) {
    guard !name.isEmpty, !changing else { return }
    changing = true
    Task {
      defer { changing = false }
      let rest = accounts.filter { $0.name != name }.map(\.name)
      guard await Asking.confirm(AccessTile(access: .github, size: 40), title: "Sign \(name) out?",
                                 body: "Every app that uses the GitHub tool on this Mac loses this account. " + (rest.isEmpty ? "Perch is empty until you connect again." : "Perch goes on as \(rest[0])."),
                                 action: "Sign out") else { return }
      // The page answers at once. The tool catches up behind it.
      accounts.removeAll { $0.name == name }
      if !accounts.contains(where: \.active), let i = accounts.indices.first { accounts[i].active = true }
      rows[.github] = accounts.isEmpty ? Row(who: "Off", how: "reads your pull requests", state: .off) : Row(who: active, how: "GitHub tool", state: .on, on: true)
      Feel.play(.step)
      let out = await run(Config.gh, ["auth", "logout", "--hostname", "github.com", "--user", name], timeout: 20)
      if out.ok { Since.clear("github." + name) }
      await loadGitHub(); await announce()
    }
  }

  /// The account in use is whose pull requests Perch shows. What was read as the one before is dropped.
  private func announce() async {
    _ = await GitHub.auth(fresh: true)
    if !active.isEmpty { UserDefaults.standard.set(active, forKey: "author") }
    changed(); NotificationCenter.default.post(name: .accountChanged, object: nil)
  }

  // MARK: Slack

  /// The guided card: Slack's create page with Perch's app filled in, then the token. It only connects: nothing
  /// that uses Slack turns on by itself.
  func guideSlack() {
    Task {
      guard await SlackSetup.start() else { return }
      rows[.slack] = Row(who: "Checking", state: .checking)
      open = .slack
      changed()
      NotificationCenter.default.post(name: .slackChanged, object: nil)
      Missions.shared.recheck()
      check(.slack, read: slack)
    }
  }

  /// Turns Send to Slack on with this channel. False when the link is not a channel's.
  func sendToSlack(channel: String) -> Bool {
    let c = channel.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Slack.id(in: c) != nil else { return false }
    UserDefaults.standard.set(c, forKey: "slackChannel")
    Feel.play(.sent); changed()
    return true
  }

  /// Picks the tool Perch's own helper runs. The first time a tool is picked, Perch asks.
  func chooseAI(_ a: Assistant?) {
    guard let a else { Assistant.choose(nil); Feel.play(.step); changed(); load(); return }
    Task {
      guard await Asking.ask(.ai, key: "ai." + a.rawValue, title: "Let Perch use \(a.name)?",
                             body: "It runs on this Mac with your own sign-in, to read pull requests and sum them up.",
                             allow: "Use \(a.name)") else { return }
      Assistant.choose(a); Feel.play(.step); changed(); load()
    }
  }

  /// Asks macOS for the folders it guards, when that is what the row waits for. False when there was nothing to ask.
  func allowFolders() -> Bool {
    guard rows[.folders]?.who == "Needs your OK" else { return false }
    Task { await Guarded.ask(for: Projects.load().map(\.folder)); load() }
    return true
  }

  // MARK: The switch of every row

  func set(_ a: Access, _ on: Bool) {
    // Turning something off is one click, done at once. Only what deletes or signs out asks first.
    func now(_ work: () -> Void) { work(); Feel.play(.step); changed(); load() }
    switch (a, on) {
    case (.github, true): connectGitHub()
    case (.github, false): signOut(active)
    case (.slack, true): open = .slack; guideSlack()
    case (.slack, false):
      Task {
        guard await Asking.confirm(AccessTile(access: .slack, size: 40), title: "Disconnect Slack?",
                                   body: "Perch deletes its Slack token from this Mac. Send to Slack and Slack missions stop. You can connect again any time.",
                                   action: "Disconnect") else { return }
        now {
          Secret.save("slack-token", "")
          Since.clear("slack")
          UserDefaults.standard.removeObject(forKey: "slackChannel")
          for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("allowed.slack.") { UserDefaults.standard.removeObject(forKey: k) }
          NotificationCenter.default.post(name: .slackChanged, object: nil)
          Missions.shared.recheck()
        }
      }
    case (.ai, true):
      open = .ai
      if let a = Assistant.allCases.first(where: \.installed) { chooseAI(a) }
    case (.ai, false): now { Assistant.choose(nil) }
    case (.login, false): now { LoginItem.set(false) }
    case (.login, true):
      if LoginItem.isOn { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }
      else { now { LoginItem.set(true) } }
    case (.folders, _), (.updates, _): break
    }
  }
}

extension Notification.Name { static let accountChanged = Notification.Name("perch.accountChanged") }

/// The same soft square for every row: a product's own mark, or a symbol, in its own color on a wash of it.
/// The shape never changes, so the color is what tells the rows apart.
struct ConnTile: View {
  var mark: Mark? = nil
  var icon = ""
  var tint: Color = .primary
  var size: CGFloat = 30
  var body: some View {
    let plain = tint == .primary || mark?.colored == true
    Group {
      if let mark { MarkView(mark: mark, size: size * 0.56) }
      else { Image(systemName: icon).font(.system(size: size * 0.46, weight: .semibold)) }
    }
    .foregroundStyle(plain ? Color.primary.opacity(0.85) : tint)
    .frame(width: size, height: size)
    .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(plain ? Color.primary.opacity(0.08) : tint.opacity(0.16)))
  }
}

/// The Connections page. Every row is built the same way: a mark, a name, one line that says who or what is
/// connected, and one switch. Green and on means connected. A row with more to it opens in place.
struct ConnectionsBody: View {
  @StateObject private var model = Connections()
  @ObservedObject private var way = BuildWay.shared
  @StateObject private var token = Box("")
  @StateObject private var channel = Box(UserDefaults.standard.string(forKey: "slackChannel") ?? "")
  @StateObject private var slackBad = Box(false)
  @StateObject private var sendOpen = Box(false)
  @ObservedObject private var missions = Missions.shared
  @StateObject private var missionsOpen = Box(false)
  /// Open when Send reviews back was turned on with no agent connected: it asks for one first.
  @StateObject private var needsAgent = Box(CommandLine.arguments.contains("--needs-agent"))
  @StateObject private var connecting = Box(false)
  let go: (SetupView.Tab) -> Void
  var changed: () -> Void = {}
  /// Which half of the page: the accounts and what Perch does with them, or the agents and the apps.
  var part = 0

  var body: some View {
    VStack(alignment: .leading, spacing: z(24)) {
      if part == 0 { accountsPart } else { agentsPart }
    }
    .toggleStyle(.switch).tint(Status.approved.color)
    .onAppear { model.changed = changed; model.load() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.load() }
    .onReceive(NotificationCenter.default.publisher(for: .slackChanged)) { _ in
      channel.v = UserDefaults.standard.string(forKey: "slackChannel") ?? ""; slackBad.v = false
    }
  }

  @ViewBuilder private var accountsPart: some View {
      group("Accounts", "The accounts Perch works with, as you.") {
        access(.github, mark: .github, more: true) { githubPanel }
        rule
        access(.slack, mark: .slack, more: true) { slackPanel }
      }
      // What Perch does for you comes first. Each runs on an agent of yours, so the agents follow, as what they need.
      group("What Perch does", "Each one runs on an agent of yours, on this Mac.") {
        sendBack
        rule
        sendToSlackRow
        rule
        access(.ai, icon: "sparkle", name: "Summaries", more: true) { aiPanel }
        rule
        guideRow
        rule
        missionsRow
      }
  }

  @ViewBuilder private var agentsPart: some View {
      group("Agents", "Connecting one adds Perch's check to its own tools. Nothing else on this Mac changes.") {
        agents
      }
      group("Open in", "Where a press on a pull request's icon takes you. Right-click it for the others.") {
        OpenInRows()
      }
      group("This Mac", "") {
        access(.login, icon: "power")
        rule
        nav(.folders, icon: "folder.fill", to: .runs)
        rule
        nav(.updates, icon: "arrow.down.circle.fill", to: .mac)
      }
  }

  private var rule: some View { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.leading, z(58)) }

  private func group<C: View>(_ title: String, _ words: String, @ViewBuilder _ content: () -> C) -> some View {
    group(title, words, content, foot: { EmptyView() })
  }

  private func group<C: View, F: View>(_ title: String, _ words: String, @ViewBuilder _ content: () -> C, @ViewBuilder foot: () -> F) -> some View {
    VStack(alignment: .leading, spacing: z(8)) {
      HStack(alignment: .firstTextBaseline, spacing: z(8)) {
        Text(title).font(.system(size: Zoom.s * 14, weight: .medium))
        if !words.isEmpty { Image(systemName: "info.circle").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.tertiary).help(words) }
      }
      .padding(.horizontal, z(4))
      VStack(spacing: 0, content: content)
        .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      foot().font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).padding(.horizontal, z(4))
    }
  }

  // MARK: Rows

  private func access(_ a: Access, mark: Mark? = nil, icon: String = "", name: String? = nil) -> some View {
    access(a, mark: mark, icon: icon, name: name, more: false) { EmptyView() }
  }

  /// A row with a switch. With `more`, a press on the row opens its details under it.
  private func access<P: View>(_ a: Access, mark: Mark? = nil, icon: String = "", name: String? = nil, more: Bool, @ViewBuilder panel: () -> P) -> some View {
    let r = model.rows[a] ?? Connections.Row(who: "Checking", state: .checking)
    let open = model.open == a
    return VStack(spacing: 0) {
      line(lead: ConnTile(mark: mark, icon: icon, tint: a == .github ? .primary : a.tint, size: z(30)), name: name ?? a.name, who: r.who, how: r.how, since: r.since, state: r.state,
           isOn: Binding(get: { r.on }, set: { model.set(a, $0) }), open: more ? open : nil) {
        if more { model.open = open ? nil : a }
      }
      if more, open {
        VStack(alignment: .leading, spacing: z(10), content: panel)
          .padding(.leading, z(58)).padding(.trailing, z(14)).padding(.bottom, z(14)).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  /// A row with no switch: it leads to the page where the thing is managed.
  private func nav(_ a: Access, icon: String, to tab: SetupView.Tab) -> some View {
    let r = model.rows[a] ?? Connections.Row(who: "Checking", state: .checking)
    return line(lead: ConnTile(icon: icon, tint: a.tint, size: z(30)), name: a.name, who: r.who, how: r.how, since: r.since, state: r.state, isOn: nil, open: false) {
      if a == .folders, model.allowFolders() { return }
      go(tab)
    }
  }

  /// Send reviews back. It needs a connected agent: turned on without one, it opens and asks to connect one first,
  /// and the one button connects the agents and turns it on.
  @ViewBuilder private var sendBack: some View {
    let ready = way.agentsDone
    let names = ListFormatter.localizedString(byJoining: way.supported.filter { way.agents[$0] == .on }.map(\.title))
    line(lead: ConnTile(icon: "arrow.uturn.backward", tint: Color(red: 0.94, green: 0.73, blue: 0.24), size: z(30)), name: "Send reviews back",
         who: !way.back ? "Off" : ready ? "On" : "Needs an agent",
         how: !way.back ? "a review that asks for changes goes to the agent that wrote the pull request" : ready ? (names.isEmpty ? "to the agent that wrote the pull request" : "through " + names) : "connect one below",
         since: nil, state: !way.back ? .off : ready ? .on : .warn,
         isOn: Binding(get: { way.back }, set: { on in
           if on, way.known, !ready { needsAgent.v = true; return }
           needsAgent.v = false; way.setBack(on); changed()
         }))
    if needsAgent.v, !ready {
      HStack(spacing: z(12)) {
        HStack(spacing: z(4)) { ForEach(way.supported) { k in AgentGlyph(kind: k, size: z(24)) } }
        Text(way.supported.isEmpty ? "Reviews go back to an agent, so turn one on below first." : "Reviews go back to an agent, so connect one first.").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: z(8))
        if connecting.v { ProgressView().controlSize(.small) }
        else if !way.supported.isEmpty {
          Button {
            connecting.v = true
            Task { await way.setUp(); connecting.v = false; if way.agentsDone { needsAgent.v = false; changed() } }
          } label: {
            Text("Connect and turn on").font(.system(size: Zoom.s * 12.5, weight: .bold)).foregroundStyle(.white)
              .padding(.horizontal, z(14)).frame(height: z(28)).background(Capsule().fill(Status.approved.color))
          }
          .buttonStyle(Press())
          .help("Connects " + ListFormatter.localizedString(byJoining: way.supported.map(\.title)))
        }
      }
      .padding(.leading, z(58)).padding(.trailing, z(14)).padding(.bottom, z(14))
    }
  }

  /// Slack missions: a Slack message that asks something of you pops up as a GTA 6 quest card. Off until turned
  /// on, and read-only: it needs Slack's read scopes, which the token for sending reviews does not have.
  @ViewBuilder private var missionsRow: some View {
    let ai = Assistant.current
    let (who, how, state): (String, String, Connections.State) = {
      switch missions.state {
      case .off: return ("Off", "a Slack message that asks something of you pops up as a GTA quest", .off)
      case .checking: return ("Checking", "reading who you are in Slack", .checking)
      case .noToken: return ("Needs Slack", "paste a Slack token below", .warn)
      case .needsScopes: return ("Needs read access", "add Slack's read scopes below", .warn)
      case .broken(let why): return ("Slack said no", why, .warn)
      case .watching(let n): return ("On", "reads \(n) conversations, read-only · " + (ai.map { "written by \($0.name)" } ?? "plain cards, no AI on"), .on)
      }
    }()
    line(lead: ConnTile(icon: "flag.checkered", tint: Color(red: 0.87, green: 0.45, blue: 0.66), size: z(30)), name: "Slack missions",
         who: who, how: how, since: nil, state: state,
         isOn: Binding(get: { missions.state != .off }, set: { on in
           guard on else { missions.setOn(false); Feel.play(.step); changed(); return }
           Task {
             guard await Asking.ask(.slack, key: "slack.missions", title: "Let Perch read your Slack?",
                                    body: "With your own token, Perch reads new direct messages, group messages and channel messages that name you. It only reads: it never posts, reacts or marks anything read. \(ai?.name ?? "Your AI tool") on this Mac turns the ones that ask something of you into missions.",
                                    allow: "Turn on") else { return }
             missions.setOn(true); missionsOpen.v = true; Feel.play(.step); changed()
           }
         }),
         open: missionsOpen.v) { missionsOpen.v.toggle() }
    if missionsOpen.v {
      VStack(alignment: .leading, spacing: z(10)) {
        switch missions.state {
        case .noToken, .needsScopes, .broken:
          if case .needsScopes = missions.state, !missions.whoAmI.isEmpty {
            Text("Connected as \(missions.whoAmI), but this token may only send. It needs to read too.")
              .font(.system(size: Zoom.s * 12.5)).foregroundStyle(Status.waiting.color).fixedSize(horizontal: false, vertical: true)
          }
          Text("Connect Slack again: the app Perch writes for you can read too.")
            .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Button("Connect Slack") { model.guideSlack() }.buttonStyle(.borderedProminent).tint(.accentColor)
        default:
          EmptyView()
        }
        HStack(spacing: z(8)) {
          Button("Show a sample") {
            for (i, m) in Mission.samples.enumerated() {
              DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.6) {
                MissionBoard.shared.post(Mission(id: m.id + "-\(Date().timeIntervalSince1970)", who: m.who, title: m.title, line: m.line,
                                                 place: m.place, icon: m.icon, link: nil, at: m.at))
              }
            }
          }
          Button("Clear the cards") { MissionBoard.shared.closeAll() }
        }
        Text("Read-only. Perch never posts, reacts or marks anything read. It reads direct messages, group messages, and channel messages that name you, @here or @channel.")
          .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      .padding(.leading, z(58)).padding(.trailing, z(14)).padding(.bottom, z(14)).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// The coding agents on this Mac. For an agent Perch can add its check to, on means the check is among its
  /// tools. For the others, on means Perch uses it at all: finds its sessions and sends it reviews.
  @ViewBuilder private var agents: some View {
    if way.known, way.kinds.isEmpty {
      Text("No coding agent on this Mac yet.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(z(14))
    }
    ForEach(Array(way.kinds.enumerated()), id: \.element) { i, k in
      let link = way.agents[k], can = way.supported.contains(k)
      line(lead: ConnTile(mark: k.mark, tint: k == .codex || k == .opencode ? .primary : k.color, size: z(30)), name: k.title,
           who: !can ? (k.enabled ? "On" : "Off") : link == .on ? "On" : link == .failed ? "That did not work" : link == .off ? "Off" : "Checking",
           how: !can ? (k.enabled ? "Perch sends it reviews and conflicts" : "Perch does not use it") : link == .on ? "Perch's check is in its tools" : link == .off ? "add Perch's check to its tools" : "",
           since: link == .on ? Since.words("agent." + k.rawValue) : nil,
           state: !can ? (k.enabled ? .on : .off) : link == .on ? .on : link == .failed ? .warn : link == .off ? .off : .checking,
           isOn: Binding(get: { can ? link == .on : k.enabled },
                         set: { on in if can { Task { if on { await way.connect(k) } else { await way.disconnect(k) } } } else { way.setEnabled(k, on); changed() } }))
      if i < way.kinds.count - 1 { rule }
    }
  }

  /// One row. `isOn` nil means no switch. `open` nil means nothing opens; true or false turns the arrow.
  private func line<L: View>(lead: L, name: String, who: String, how: String, since: String?, state: Connections.State,
                             isOn: Binding<Bool>?, open: Bool? = nil, tap: (() -> Void)? = nil) -> some View {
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
      if let isOn {
        if state == .checking { ProgressView().controlSize(.small).frame(width: z(40)) }
        else { Toggle("", isOn: isOn).labelsHidden() }
      }
      // The same narrow column on every row, so the switches stand in one line.
      Image(systemName: isOn == nil ? "chevron.right" : "chevron.down").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(.tertiary)
        .rotationEffect(.degrees(open == true ? 180 : 0)).opacity(open == nil ? 0 : 1).frame(width: z(14))
    }
    .padding(.horizontal, z(14)).frame(minHeight: z(58))
    .contentShape(Rectangle())
    .onTapGesture { tap?() }
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func dot(_ s: Connections.State) -> some View {
    switch s {
    case .checking: Circle().fill(Color.primary.opacity(0.2)).frame(width: z(8), height: z(8))
    case .on: Circle().fill(Status.approved.color).frame(width: z(8), height: z(8))
    case .warn: Circle().fill(Status.waiting.color).frame(width: z(8), height: z(8))
    case .off: Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1.5).frame(width: z(8), height: z(8))
    }
  }

  // MARK: What opens under a row

  /// Every GitHub account on this Mac. A press makes one the active one. No sign-out in between.
  @ViewBuilder private var githubPanel: some View {
    ForEach(model.accounts) { a in
      HStack(spacing: z(10)) {
        Image(systemName: a.active ? "checkmark.circle.fill" : "circle").font(.system(size: Zoom.s * 15))
          .foregroundStyle(a.active ? Status.approved.color : Color.secondary)
        Text(a.name).font(.system(size: Zoom.s * 13, weight: a.active ? .semibold : .medium))
        if a.active { Text("In use").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary) }
        Spacer(minLength: z(8))
        Button("Sign out") { model.signOut(a.name) }.buttonStyle(.plain).font(.system(size: Zoom.s * 12.5, weight: .medium)).foregroundStyle(.secondary)
      }
      .frame(height: z(28)).contentShape(Rectangle())
      .onTapGesture { model.switchTo(a.name) }
    }
    Button(model.accounts.isEmpty ? "Connect GitHub" : "Add an account") { model.connectGitHub() }
  }

  @ViewBuilder private var slackPanel: some View {
    if (Secret.get("slack-token") ?? "") != "" {
      Button("Connect again") { model.guideSlack() }
    } else {
      Text("Three short steps in Slack. Perch writes the app for you, so there is nothing to pick.")
        .font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Button("Connect Slack") { model.guideSlack() }.buttonStyle(.borderedProminent).tint(.accentColor)
    }
  }

  /// The review guide: on by default. It reads with the AI of Summaries, and stands without one.
  @ViewBuilder private var guideRow: some View {
    let on = GuideStore.isOn, ai = Assistant.current
    line(lead: ConnTile(icon: "signpost.right.fill", tint: Color(red: 0.36, green: 0.55, blue: 0.96), size: z(30)), name: "Review guide",
         who: on ? "On" : "Off",
         how: !on ? "the few places of a pull request a person has to read" : ai.map { "read by \($0.name), checked against the diff" } ?? "sorted by Perch, with no AI on",
         since: nil, state: on ? .on : .off,
         isOn: Binding(get: { GuideStore.isOn }, set: { GuideStore.setOn($0); Feel.play(.step); changed(); model.objectWillChange.send() }))
  }

  /// Send to Slack: a pull request goes to a channel, as you. Its own switch, off until you turn it on, and the
  /// channel is asked for only then.
  @ViewBuilder private var sendToSlackRow: some View {
    let connected = (Secret.get("slack-token") ?? "") != ""
    let on = Slack.channel != nil
    line(lead: ConnTile(icon: "paperplane.fill", tint: Access.slack.tint, size: z(30)), name: "Send to Slack",
         who: on ? "On" : "Off", how: on ? "right-click a pull request, Send to Slack" : "a pull request goes to a channel you pick, as you",
         since: nil, state: on ? (connected ? .on : .warn) : .off,
         isOn: Binding(get: { on || sendOpen.v }, set: { v in
           if v { sendOpen.v = true; Feel.play(.step) }
           else {
             sendOpen.v = false; slackBad.v = false
             UserDefaults.standard.removeObject(forKey: "slackChannel"); channel.v = ""
             Feel.play(.step); changed()
           }
         }),
         open: on ? sendOpen.v : nil) { if on { sendOpen.v.toggle() } }
    if sendOpen.v {
      VStack(alignment: .leading, spacing: z(10)) {
        if !connected {
          HStack(spacing: z(10)) {
            Text("Connect Slack first.").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary)
            Button("Connect Slack") { model.guideSlack() }.buttonStyle(.borderedProminent).tint(.accentColor)
          }
        } else {
          TextField("", text: $channel.v, prompt: Text("Channel link: in Slack, right-click a channel, Copy link")).textFieldStyle(.roundedBorder)
          HStack(spacing: z(10)) {
            Button(on ? "Save" : "Turn on") {
              slackBad.v = !model.sendToSlack(channel: channel.v)
              if !slackBad.v { sendOpen.v = false }
            }
            .buttonStyle(.borderedProminent).tint(.accentColor)
            if slackBad.v { Text("That is not a channel link.").font(.system(size: Zoom.s * 12.5)).foregroundStyle(Status.waiting.color) }
          }
        }
      }
      .padding(.leading, z(58)).padding(.trailing, z(14)).padding(.bottom, z(14))
    }
  }

  @ViewBuilder private var aiPanel: some View {
    AssistantPicker(choice: Binding(get: { Assistant.current }, set: { model.chooseAI($0) }))
    Text("It reads each review to tell amber from red, and gives pull requests short names. With it off, Perch uses GitHub's own review state.")
      .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
    .onReceive(m.$signInState.map(\.code).removeDuplicates()) { _ in copied.v = false }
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
    .onReceive(m.$signInState) { phase in if case .idle = phase { Asking.finish(true) } }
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
      guard await Asking.confirm(tile, title: "Uninstall Perch?",
                                 body: "Perch turns off open at login, deletes its settings and notes, and moves itself to the Trash. Your code and your GitHub sign-in stay.",
                                 action: "Uninstall") else { return }
      await run()
    }
  }

  private static func run() async {
    let fm = FileManager.default
    let id = Bundle.main.bundleIdentifier ?? "dev.perch.Perch"
    let lib = NSHomeDirectory() + "/Library"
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
