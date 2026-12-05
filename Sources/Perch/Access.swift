// Every connection Perch makes and every permission it needs, in one place. Perch asks before it reaches out:
// a small card says what it is about to do and why, and only then does macOS show its own question, if it has
// one. The Connections page in Settings shows where each one stands, and fixes it in one click.
import AppKit
import SwiftUI

/// One connection or permission.
enum Access: String, CaseIterable, Identifiable {
  case github, ai, t3, slack, links, folders, login, updates
  var id: String { rawValue }

  var name: String {
    switch self {
    case .github: return "GitHub"
    case .ai: return "AI"
    case .t3: return "T3 Code"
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
    case .t3: return "bubble.left.fill"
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
    case .t3: return Color(red: 0.48, green: 0.52, blue: 0.98)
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
  let access: Access
  var size: CGFloat = 28
  var body: some View {
    Image(systemName: access.icon).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(access.tint.gradient))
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
    let k = key ?? access.rawValue
    if once, allowed(k) { return true }
    // A test or a picture runs without anyone to answer: the card would wait for ever.
    if CommandLine.arguments.count > 1, !CommandLine.arguments.contains(where: { $0.hasPrefix("--ask") }) { return true }
    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      show(access, title: title, body: body, allow: allow) { c.resume(returning: $0) }
    }
    if ok, once { UserDefaults.standard.set(true, forKey: "allowed." + k) }
    return ok
  }

  private static func show(_ access: Access, title: String, body: String, allow: String, done: @escaping (Bool) -> Void) {
    finish(false)  // only one card at a time: an older question counts as "Not now"
    answer = done
    let card = AskCard(access: access, title: title, text: body, allow: allow) { finish($0) }
    let host = NSHostingView(rootView: card)
    let size = NSSize(width: 340, height: ceil(host.fittingSize.height))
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

  fileprivate static func finish(_ ok: Bool) {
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
  let access: Access
  let title: String
  let text: String
  let allow: String
  let answer: (Bool) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 46, height: 46)
        HStack(spacing: 4) { ForEach(0..<3) { _ in Circle().fill(Color.primary.opacity(0.25)).frame(width: 4, height: 4) } }
        AccessTile(access: access, size: 40).padding(3)
      }
      .padding(.top, 26)
      Text(title).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 16)
      Text(text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
      HStack(spacing: 8) {
        Button { answer(false) } label: { Text("Not now").frame(maxWidth: .infinity) }
          .keyboardShortcut(.cancelAction)
        Button { answer(true) } label: { Text(allow).fontWeight(.semibold).frame(maxWidth: .infinity) }
          .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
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

// MARK: - The Connections page

@MainActor
final class Connections: ObservableObject {
  struct Row { var line: String; var state: State; var action: String? = nil }
  enum State { case on, off, warn, checking }

  @Published var rows: [Access: Row] = [:]
  let onboard = Onboard()

  func load() {
    for a in Access.allCases where rows[a] == nil { rows[a] = Row(line: "Checking", state: .checking) }
    rows[.ai] = ai(); rows[.t3] = t3(); rows[.links] = links(); rows[.folders] = folders(); rows[.updates] = Row(line: "Version \(Updater.current). New versions install on their own while Perch is out of sight", state: .on)
    Task { rows[.github] = await github() }
    Task { rows[.slack] = await slack() }
    Task { rows[.login] = await login() }
  }

  private func github() async -> Row {
    guard Tools.has(Config.gh) else { return Row(line: "The GitHub tool is not on this Mac yet", state: .warn, action: "Install") }
    let r = await run(Config.gh, ["api", "user", "-q", ".login"], timeout: 20)
    let name = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    return r.ok && !name.isEmpty ? Row(line: "Signed in as \(name)", state: .on) : Row(line: "Not signed in", state: .warn, action: "Sign in")
  }

  private func ai() -> Row {
    guard let a = Assistant.current else { return Row(line: "None picked. Perch uses GitHub's own review state", state: .off, action: "Choose") }
    return Row(line: "\(a.name) on \(a.model), with your own sign-in", state: .on, action: "Change")
  }

  private func t3() -> Row {
    guard T3.installed else { return Row(line: "Not on this Mac", state: .off, action: "Get T3 Code") }
    guard T3.cli != nil else { return Row(line: "Found, but its t3 command is missing, so reviews cannot be sent to a chat", state: .warn, action: "Open T3 Code") }
    return Row(line: Settings.relayReviews ? "Reviews go back to the chat that wrote the pull request" : "Shows which chat wrote each pull request", state: .on, action: "Options")
  }

  private func slack() async -> Row {
    let token = Secret.get("slack-token") ?? ""
    guard !token.isEmpty, Slack.channel != nil else { return Row(line: "Not set up. Send a pull request to your review channel as you", state: .off, action: "Set up") }
    var req = URLRequest(url: URL(string: "https://slack.com/api/auth.test")!, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return Row(line: "Slack did not answer. Perch tries again when you send", state: .warn, action: "Options")
    }
    if j["ok"] as? Bool == true { return Row(line: "Posts as \(j["user"] as? String ?? "you") in \(j["team"] as? String ?? "your workspace")", state: .on, action: "Options") }
    return Row(line: "The token no longer works. Paste a new one", state: .warn, action: "Fix")
  }

  private func links() -> Row {
    let browser = Links.browser.map { $0.deletingPathExtension().lastPathComponent } ?? "your browser"
    if Links.wanted && Links.active { return Row(line: "Your pull request links open here. Every other link goes to \(browser)", state: .on, action: "Options") }
    return Row(line: "Links open in \(browser)", state: .off, action: "Options")
  }

  private func folders() -> Row {
    let all = Projects.load().map(\.folder)
    guard !all.isEmpty else { return Row(line: "No project folders yet", state: .off, action: "Add") }
    let guarded = all.filter { Guarded.area(of: $0) != nil }
    let areas = Array(Set(guarded.compactMap(Guarded.area))).sorted()
    // A folder macOS guards is only looked into once you said yes, so this page never sets off its question.
    if !guarded.isEmpty, !Asking.allowed("folders." + areas.joined(separator: ",")) {
      return Row(line: "\(guarded.count == 1 ? "One folder is" : "\(guarded.count) folders are") in \(areas.joined(separator: ", ")). Perch needs your OK to look there", state: .warn, action: "Allow")
    }
    let missing = all.filter { !FileManager.default.fileExists(atPath: $0) }
    if !missing.isEmpty { return Row(line: "\(missing.count == 1 ? "A folder was" : "\(missing.count) folders were") moved or deleted", state: .warn, action: "Fix") }
    return Row(line: all.count == 1 ? "One folder" : "\(all.count) folders", state: .on, action: "Options")
  }

  private func login() async -> Row {
    guard LoginItem.isOn else { return Row(line: "Off. Open Perch yourself after you log in", state: .off, action: "Turn on") }
    // The file can be there while Login Items in System Settings has it switched off.
    let r = await run("/bin/launchctl", ["print", "gui/\(getuid())/\(LoginItem.label)"], timeout: 5)
    return r.ok ? Row(line: "Perch opens when you log in, and comes back if it ever quits", state: .on)
                : Row(line: "Switched off in System Settings, Login Items", state: .warn, action: "Open")
  }

  func act(_ a: Access, go: @escaping (SetupView.Tab) -> Void) {
    switch a {
    case .github:
      if Tools.has(Config.gh) { onboard.signIn() } else { onboard.install() }
      watchGitHub()
    case .ai: go(.ai)
    case .t3: if T3.installed { go(.t3) } else { openLink("https://t3.codes") }
    case .slack: go(.slack)
    case .links: go(.general)
    case .folders:
      if rows[.folders]?.action == "Allow" {
        Task { await Guarded.ask(for: Projects.load().map(\.folder)); load() }
      } else { go(.runs) }
    case .login:
      if LoginItem.isOn { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }
      else {
        Task {
          guard await Asking.ask(.login, title: "Open Perch when you log in?",
                              body: "It waits in the menu bar from the moment your Mac starts.", allow: "Turn on", once: false) else { return }
          LoginItem.set(true); load()
        }
      }
    case .updates: go(.general)
    }
  }

  /// After a sign-in or an install, the row follows along until GitHub answers.
  private func watchGitHub() {
    Task {
      for _ in 0..<120 {
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let r = await github()
        if r.state == .on || (r.action == "Sign in" && rows[.github]?.action == "Install") {
          rows[.github] = r
          if r.state == .on { Feel.play(.approved); return }
          onboard.signIn()
        }
        if !onboard.busy.isEmpty { rows[.github] = Row(line: onboard.busy + (onboard.code.isEmpty ? "" : ". Your code \(onboard.code) is copied"), state: .checking) }
      }
    }
  }
}

/// The Connections page: one card, one row each, what it is, where it stands, and the one thing to do.
struct ConnectionsBody: View {
  @StateObject private var model = Connections()
  let go: (SetupView.Tab) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: z(10)) {
      VStack(spacing: 0) {
        ForEach(Array(Access.allCases.enumerated()), id: \.element) { i, a in
          row(a)
          if i < Access.allCases.count - 1 { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.leading, z(58)) }
        }
      }
      .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
      .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      Text("Perch asks before it connects to anything new.")
        .font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary).padding(.horizontal, z(4))
    }
    .onAppear { model.load() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.load() }
  }

  private func row(_ a: Access) -> some View {
    let r = model.rows[a] ?? Connections.Row(line: "Checking", state: .checking)
    return HStack(spacing: z(14)) {
      AccessTile(access: a, size: z(30))
      VStack(alignment: .leading, spacing: z(2)) {
        Text(a.name).font(.system(size: Zoom.s * 14, weight: .semibold))
        Text(r.line).font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: z(12))
      mark(r.state)
      if let act = r.action {
        Button(act) { model.act(a, go: go) }.controlSize(.regular)
      }
    }
    .padding(.horizontal, z(14)).padding(.vertical, z(12))
  }

  @ViewBuilder private func mark(_ s: Connections.State) -> some View {
    switch s {
    case .checking: ProgressView().controlSize(.small)
    case .on: Image(systemName: "checkmark.circle.fill").font(.system(size: Zoom.s * 15)).foregroundStyle(Status.approved.color)
    case .warn: Image(systemName: "exclamationmark.circle.fill").font(.system(size: Zoom.s * 15)).foregroundStyle(Status.waiting.color)
    case .off: Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5).frame(width: z(14), height: z(14))
    }
  }
}
