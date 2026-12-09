// The one screen that asks what the app cannot guess. It is the welcome on the first start
// and Settings after that.
import AppKit
import SwiftUI

/// Starts the app at login and brings it back if it crashes, with a launch agent the app writes itself.
enum LoginItem {
  static let label = "dev.perch.Perch"
  static var file: URL {
    URL(fileURLWithPath: NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist")
  }
  static var isOn: Bool { FileManager.default.fileExists(atPath: file.path) }

  static func set(_ on: Bool) {
    guard on else { try? FileManager.default.removeItem(at: file); return }
    guard let exe = Bundle.main.executablePath, Bundle.main.bundlePath.hasSuffix(".app") else { return }
    let plist: [String: Any] = [
      "Label": label,
      "ProgramArguments": [exe],
      "RunAtLoad": true,
      "KeepAlive": ["SuccessfulExit": false],
      // Dev servers the app starts must outlive it.
      "AbandonProcessGroup": true,
      "ProcessType": "Interactive",
    ]
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    (plist as NSDictionary).write(to: file, atomically: true)
  }

  /// The app may have been moved since the agent was written. Point the agent at where it is now.
  static func refresh() {
    guard isOn, let exe = Bundle.main.executablePath,
          let now = NSDictionary(contentsOf: file)?["ProgramArguments"] as? [String], now.first != exe else { return }
    set(true)
  }
}

struct SetupView: View {
  /// The part to show the next time the page opens, when something else in the app sent you here.
  static var wanted: Tab?
  static func open(_ t: Tab) {
    wanted = t
    NotificationCenter.default.post(name: .openSettings, object: nil)
    NotificationCenter.default.post(name: .settingsTab, object: nil)
  }
  let first: Bool
  var done: () -> Void
  /// The Settings window, in place of the small panel of the first start. It saves as you change things,
  /// and `done` then says that settings changed.
  var page = false
  @StateObject private var tab = Box(Tab(rawValue: argValue("--settings") ?? "") ?? .general)
  @StateObject private var repos = Box(Repos.all)
  @StateObject private var found = Box<[(name: String, open: Int)]>([])
  @StateObject private var author = Box(Settings.author)
  @StateObject private var reviewer = Box(Settings.reviewer)
  @StateObject private var projects = Box(Projects.load())
  @StateObject private var channel = Box(UserDefaults.standard.string(forKey: "slackChannel") ?? "")
  @StateObject private var token = Box(Secret.get("slack-token") ?? "")
  @StateObject private var oldToken = Box(Secret.hasOld("slack-token"))  // one left in the keychain by an earlier version
  @StateObject private var login = Box(LoginItem.isOn || !Settings.isSetUp)
  @StateObject private var sounds = Box(Feel.sounds)
  @StateObject private var taps = Box(Feel.taps)
  @StateObject private var look = Box(Look.choice)
  @StateObject private var historyMine = Box(Settings.historyMine)
  @StateObject private var historyReview = Box(Settings.historyReview)
  @StateObject private var touring = Box("")  // the sound playing now, while Settings plays them all
  @StateObject private var newest = Box<String?>(nil)  // the latest released version, once asked
  @StateObject private var updating = Box("")
  @StateObject private var assistant = Box(Assistant.current)
  @StateObject private var gh = Box("")  // what the GitHub CLI said: a login, or why not
  @StateObject private var saved = Box("")  // the edits as last saved, so the page saves only what changed
  @StateObject private var query = Box("")  // what is typed in the sidebar's search

  private var ready: Bool { !repos.v.isEmpty && !author.v.trimmingCharacters(in: .whitespaces).isEmpty }

  @ViewBuilder var body: some View { if page { pageBody } else { panel } }

  /// The pages of the Settings window, one at a time.
  enum Tab: String, CaseIterable, Identifiable {
    case general, mac, connections, agents, repos, pulls, runs, sounds, keys
    var id: String { rawValue }
    var name: String {
      switch self {
      case .general: return "Appearance"
      case .mac: return "This Mac"
      case .connections: return "Accounts"
      case .agents: return "Agents and apps"
      case .repos: return "Repositories"
      case .pulls: return "Pull requests"
      case .runs: return "Local runs"
      case .sounds: return "Sounds and taps"
      case .keys: return "Shortcuts"
      }
    }
    var icon: String {
      switch self {
      case .general: return "paintbrush.pointed.fill"
      case .mac: return "laptopcomputer"
      case .connections: return "person.crop.circle.fill"
      case .agents: return "terminal.fill"
      case .repos: return "shippingbox.fill"
      case .pulls: return "arrow.triangle.pull"
      case .runs: return "play.fill"
      case .sounds: return "speaker.wave.2.fill"
      case .keys: return "command"
      }
    }
    /// What the sidebar's search finds this page by, beside its name.
    var words: String {
      switch self {
      case .general: return "theme appearance dark light zoom size window review history dots"
      case .mac: return "login startup update version uninstall shortcut quick look"
      case .connections: return "github slack token channel summaries ai guide missions send back"
      case .agents: return "agents claude codex open in ide editor default app folders"
      case .repos: return "repository repositories"
      case .pulls: return "github name reviewer pull requests login"
      case .runs: return "local runs folder command server branch project"
      case .sounds: return "sounds taps haptics trackpad"
      case .keys: return "shortcuts keys keyboard"
      }
    }
    /// The square behind its icon, the way System Settings colors each page.
    var tint: Color {
      switch self {
      case .general: return Color(red: 0.36, green: 0.55, blue: 1.00)
      case .mac: return Color(red: 0.55, green: 0.56, blue: 0.62)
      case .connections: return Color(red: 0.30, green: 0.68, blue: 0.95)
      case .agents: return Color(red: 0.85, green: 0.47, blue: 0.34)
      case .repos: return Color(red: 0.48, green: 0.52, blue: 0.98)
      case .pulls: return Color(red: 0.62, green: 0.45, blue: 0.95)
      case .runs: return Color(red: 0.22, green: 0.76, blue: 0.62)
      case .sounds: return Color(red: 0.95, green: 0.38, blue: 0.55)
      case .keys: return Color(red: 0.55, green: 0.56, blue: 0.62)
      }
    }
  }

  /// A type size: the panel's own, or a bigger one that follows the window's size on the page.
  private func f(_ size: CGFloat) -> CGFloat { page ? Zoom.s * (size + 2) : size }

  /// One group of settings: a section of the form in the panel, a titled card on the page.
  @ViewBuilder private func group<C: View>(_ title: String = "", _ icon: String = "", _ tint: Color = .clear, note words: String = "",
                                           @ViewBuilder _ content: () -> C) -> some View {
    if page {
      VStack(alignment: .leading, spacing: z(8)) {
        if !title.isEmpty, title != tab.v.name {
          Text(title).font(.system(size: z(14), weight: .medium)).padding(.leading, z(4))
        }
        _VariadicView.Tree(CardRows()) { content() }
          .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
          .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        if !words.isEmpty { note(words).padding(.horizontal, z(4)) }
      }
    } else {
      Section { content() } header: { if !title.isEmpty { head(title, icon, tint) } } footer: { if !words.isEmpty { note(words) } }
    }
  }

  @ViewBuilder private var s0: some View {
    if first {
      Section {
        HStack(spacing: 14) {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
          VStack(alignment: .leading, spacing: 3) {
            Text("Welcome to Perch").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Your pull requests and local runs, in one quiet window.").foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 6)
      }
    }
  }

  @ViewBuilder private var s1: some View {
    if !first {
      group("Updates", "arrow.down.circle.fill", Color(red: 0.37, green: 0.75, blue: 0.47),
            note: "Perch updates itself. It looks for a new version every few hours and installs it while its window is out of sight.") {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Perch \(Updater.current)").font(.system(size: f(13), weight: .semibold))
            Text(updateWords).font(.system(size: f(11.5))).foregroundStyle(.secondary)
          }
          Spacer()
          if !updating.v.isEmpty { ProgressView().controlSize(.small) }
          Button(hasUpdate ? "Update now" : "Check now", action: checkUpdate).disabled(!updating.v.isEmpty)
        }
      }
    }
  }

  @ViewBuilder private var s2: some View {
    group("Repositories", "shippingbox.fill", Color(red: 0.48, green: 0.52, blue: 0.98),
          note: "Tick every repository you work in. Each one gets its own part of the list.") {
      RepoPicker(picked: $repos.v, found: found.v) {}
    }
  }

  @ViewBuilder private var s3: some View {
    group("Pull requests", "arrow.triangle.pull", Color(red: 0.30, green: 0.60, blue: 1.00),
          note: gh.v.isEmpty ? "The reviewer is whose approval counts." : gh.v) {
      field("Your GitHub name", "login", $author.v)
      field("Reviewer", "optional", $reviewer.v)
    }
  }

  @ViewBuilder private var s4: some View {
    group("Local runs", "play.fill", Color(red: 0.22, green: 0.76, blue: 0.82),
          note: "Write {branch} in a command to pick a branch when you run it. A command can name its steps by printing lines that start with STAGE.") {
      ForEach($projects.v) { $p in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 10) {
            Image(systemName: "folder.fill").foregroundStyle(.secondary)
            TextField("", text: $p.name, prompt: Text("name")).labelsHidden().textFieldStyle(.plain)
              .font(.system(size: f(13), weight: .semibold))
            Button { projects.v.removeAll { $0.id == p.id } } label: { Image(systemName: "minus.circle.fill") }
              .buttonStyle(.plain).foregroundStyle(.tertiary).help("Remove \(p.folder)")
          }
          .help(p.folder)
          ForEach($p.runs) { $o in
            HStack(spacing: 8) {
              Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(.tertiary).frame(width: 16)
              TextField("", text: $o.name, prompt: Text("name")).labelsHidden().textFieldStyle(.plain)
                .font(.system(size: f(12), weight: .medium)).frame(width: page ? z(150) : 116)
              TextField("", text: $o.command, prompt: Text("command that starts it")).labelsHidden().textFieldStyle(.plain)
                .font(.system(size: f(11.5), design: .monospaced)).foregroundStyle(.secondary)
              Button { p.runs.removeAll { $0.id == o.id } } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Remove this way to run")
            }
          }
          Button { p.runs.append(RunOption(name: "", command: "")) } label: { Label("Add a way to run", systemImage: "plus").font(.system(size: f(11.5))) }
            .buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading, 24)
        }
        .padding(.vertical, 2)
      }
      Button(action: addFolder) { Label("Add a folder", systemImage: "plus") }
        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
    }
  }

  @ViewBuilder private var s5: some View {
    group("Slack", "paperplane.fill", Color(red: 0.98, green: 0.47, blue: 0.68),
          note: "Perch posts a pull request to your review channel as you: right-click it and choose Send to Slack.\n" + Slack.steps + "\nThe token can only send messages as you. It stays on this Mac, in a file only you can read.") {
      HStack {
        if page {
          Text("User token")
          Spacer(minLength: z(12))
          SecureField("", text: $token.v, prompt: Text(oldToken.v ? "Saved. Paste a new one to replace it" : "xoxp-"))
            .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(maxWidth: z(300))
        } else {
          SecureField("User token", text: $token.v, prompt: Text(oldToken.v ? "Saved. Paste a new one to replace it" : "xoxp-"))
        }
      }
      field("Channel link", "right-click a channel, Copy link", $channel.v)
    }
  }

  @ViewBuilder private var s6: some View {
    group("AI", "sparkle", Color(red: 0.85, green: 0.47, blue: 0.34),
          note: "Perch runs the tool of the subscription you already have, signed in as you. It reads each review to tell amber from red, and gives stacks and pull requests short names. It asks only when something changes and keeps the answers. With none, Perch uses GitHub's own review state.") {
      AssistantPicker(choice: $assistant.v)
    }
  }

  @ViewBuilder private var s7: some View {
    group("Agents", "terminal.fill", Color(red: 0.48, green: 0.52, blue: 0.98),
          note: "Perch talks to the coding agents on this Mac directly, over the Agent Client Protocol, whichever app you run them in: T3 Code, Orca, a terminal. For Claude Code and Codex it installs a small adapter in its own folder, never on the Mac at large. It finds the session that wrote each pull request, and with the switch on, a review that still needs a change goes back to that session, which fixes it or says why it should stay. Perch never runs an agent you did not ask for.") {
      AgentsRows()
      Toggle("Send a review back to the agent that wrote the pull request", isOn: Binding(get: { BuildWay.shared.back }, set: { BuildWay.shared.setBack($0) }))
    }
  }

  @ViewBuilder private var s8: some View {
    if !first {
      group("Window", "macwindow", Color(red: 0.55, green: 0.55, blue: 0.62),
            note: "Command-plus and Command-minus change it from the window too. Command-zero goes back to 100%.") {
        ZoomRow()
      }
    }
  }

  /// How the app looks. Both apply as you click, with no Save needed.
  @ViewBuilder private var sLook: some View {
    group("Appearance", note: "System follows your Mac, and changes with it.") {
      HStack {
        Text("Theme")
        Spacer(minLength: z(12))
        Picker("", selection: Binding(get: { look.v }, set: { look.v = $0; Look.choice = $0; Feel.play(.step) })) {
          Text("System").tag("")
          Text("Light").tag("light")
          Text("Dark").tag("dark")
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
      }
    }
    group("Review history", note: "Each dot on a row is one review. With the switch off, a row shows only where it stands now: the last review, or the wait for the next one. The page of a pull request always shows them all.") {
      Toggle("Every review on my pull requests", isOn: Binding(get: { historyMine.v }, set: { historyMine.v = $0; Settings.historyMine = $0; changed() }))
      Toggle("Every review on pull requests I review", isOn: Binding(get: { historyReview.v }, set: { historyReview.v = $0; Settings.historyReview = $0; changed() }))
    }
  }

  /// A setting that shows in the lists changed: draw them again now.
  private func changed() { (NSApp.delegate as? AppDelegate)?.prs.objectWillChange.send() }

  @ViewBuilder private var s9: some View {
    group("Sounds and taps", "speaker.wave.2.fill", Color(red: 0.95, green: 0.45, blue: 0.62),
          note: "A merge, an approval, a review that asks for changes, a server that comes up, a link you copy: each has its own small sound. Taps are felt on a trackpad that can give them.") {
      Toggle("Sounds", isOn: Binding(get: { sounds.v }, set: { sounds.v = $0; Feel.sounds = $0; if $0 { Feel.play(.approved) } }))
      Toggle("Trackpad taps", isOn: Binding(get: { taps.v }, set: { taps.v = $0; Feel.taps = $0; if $0 { Feel.play(.tap) } }))
      if sounds.v {
        HStack {
          Text(touring.v.isEmpty ? "Hear what each moment sounds like" : touring.v).foregroundStyle(touring.v.isEmpty ? Color.primary : Color.accentColor)
          Spacer()
          Button("Play them") { tour() }.disabled(!touring.v.isEmpty)
        }
      }
    }
  }

  @ViewBuilder private var s10: some View {
    group(page ? "Shortcut" : "", note: "") {
      HStack {
        Text(page ? "Quick look from any app" : "Open Perch from any app")
        Spacer()
        KeyCaps(keys: ["⌥", "Space"])
      }
    }
  }

  @ViewBuilder private var s11: some View {
    group(page ? "This Mac" : "",
          note: "Everything stays on this Mac. Settings: the app's preferences. Review notes, pictures and run logs: ~/Library/Application Support/Perch.") {
      Toggle("Open at login", isOn: $login.v)
    }
  }

  /// Settings in a window of their own: a sidebar of glass with the parts, the chosen part on the app's sheet
  /// beside it, under a glass pill that picks a part of the page.
  private var pageBody: some View {
    HStack(spacing: 0) {
      sidebar
      ZStack(alignment: .top) {
        ScrollView {
          VStack(alignment: .leading, spacing: z(26)) {
            Text(tab.v.name).font(.system(size: z(22), weight: .bold)).padding(.leading, z(4)).padding(.bottom, z(-8))
            content
          }
            .frame(maxWidth: z(620), alignment: .leading)
            .padding(.horizontal, z(28)).padding(.top, z(52)).padding(.bottom, z(40))
            .frame(maxWidth: .infinity)
            .id(tab.v)
        }
        .scrollIndicators(.automatic)
        .background(QuietScroller())
        // The page fades out under the title bar as it scrolls, instead of being cut by its edge.
        LinearGradient(stops: [.init(color: deskColor, location: 0), .init(color: deskColor, location: 0.5), .init(color: deskColor.opacity(0), location: 1)],
                       startPoint: .top, endPoint: .bottom)
          .frame(height: z(44)).allowsHitTesting(false)
        Color.clear.frame(height: z(40)).background(WindowDragArea())
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(deskColor)
    }
    .font(.system(size: Zoom.s * 13.5))
    .toggleStyle(RowSwitch())
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea()
    .onAppear(perform: detect)
    .onAppear { if let t = Self.wanted { tab.v = t; Self.wanted = nil } }
    .onReceive(NotificationCenter.default.publisher(for: .settingsTab)) { _ in if let t = Self.wanted { go(t) ; Self.wanted = nil } }
    .task { found.v = await Repos.suggest() }
    .task { newest.v = await Updater.latestVersion() ?? "" }
    .onAppear { saved.v = edits }
    .task(id: edits) { await autosave() }
    // Closing the window keeps what was typed last, even within the moment the page waits.
    .onDisappear { Task { await autosave(now: true) } }
  }

  /// The chosen page.
  @ViewBuilder private var content: some View {
    switch tab.v {
    case .general: sLook; s8
    case .mac: s10; s11; s1; UninstallRow()
    case .connections: ConnectionsBody(go: { go($0) }, changed: pickUp, part: 0)
    case .agents: ConnectionsBody(go: { go($0) }, changed: pickUp, part: 1)
    case .repos: s2
    case .pulls: s3
    case .runs: s4
    case .sounds: s9
    case .keys: ShortcutsBody()
    }
  }

  /// Everything on the page that waits to be saved, as one value. When it changes, the page saves itself.
  private var edits: String {
    [repos.v.joined(separator: ","), author.v, reviewer.v, channel.v, token.v,
     projects.v.map { p in ([p.name, p.folder] + p.runs.flatMap { [$0.name, $0.command] }).joined(separator: "|") }.joined(separator: ";")]
      .joined(separator: "\n")
  }

  /// Saves what changed a moment after the last change, so typing in a field does not save each letter.
  /// A page that cannot be saved yet (no repository, no GitHub name) keeps what was saved before.
  private func autosave(now: Bool = false) async {
    guard edits != saved.v else { return }
    if !now { try? await Task.sleep(nanoseconds: 600_000_000); if Task.isCancelled { return } }
    guard ready else { return }
    saved.v = edits
    save()
  }

  /// The pages in the sidebar, in groups with a gap between them.
  private static let groups: [[Tab]] = [[.general, .mac], [.connections, .agents], [.repos, .pulls, .runs], [.sounds, .keys]]

  private func matches(_ t: Tab) -> Bool {
    let q = query.v.trimmingCharacters(in: .whitespaces).lowercased()
    return q.isEmpty || t.name.lowercased().contains(q) || t.words.contains(q)
  }

  /// The sidebar: a search, who you are on GitHub, and the pages as a list.
  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Room for the window's buttons, and a place to drag the window by.
      Color.clear.frame(height: z(46)).background(WindowDragArea())
      SearchField(text: $query.v) { if let t = Tab.allCases.first(where: matches) { go(t); query.v = "" } }
      AccountRow(login: author.v.trimmingCharacters(in: .whitespaces)) { go(.pulls) }
        .padding(.top, z(16)).padding(.bottom, z(14))
      ScrollView {
        VStack(alignment: .leading, spacing: z(14)) {
          let found = Self.groups.map { $0.filter(matches) }.filter { !$0.isEmpty }
          ForEach(Array(found.enumerated()), id: \.offset) { _, g in
            VStack(spacing: z(2)) {
              ForEach(g) { t in TabRow(tab: t, on: tab.v == t) { go(t); query.v = "" } }
            }
          }
          if found.isEmpty {
            Text("Nothing matches").font(.system(size: z(13))).foregroundStyle(.secondary).padding(.horizontal, z(8)).padding(.top, z(4))
          }
        }
      }
      .scrollIndicators(.never)
      if Updater.current != "0" {
        Text("Perch \(Updater.current)").font(.system(size: z(11))).foregroundStyle(.tertiary).padding(.leading, z(8)).padding(.top, z(8))
      }
    }
    .padding(.horizontal, z(12)).padding(.bottom, z(14))
    .frame(width: z(240))
    .frame(maxHeight: .infinity)
    .background(SidebarGlass())
    .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1) }
  }

  private func go(_ t: Tab) {
    guard tab.v != t else { return }
    Feel.play(.step)
    tab.v = t
  }


  private var panel: some View {
    VStack(spacing: 0) {
      Form {
        s0
        s1
        s2
        s3
        s4
        s5
        s6
        s7
        s8
        s9
        s10
        s11
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
      .controlSize(.small)
      .scrollIndicators(.automatic)
      .background(QuietScroller())
      .environment(\.defaultMinListRowHeight, 30)
      HStack {
        Spacer()
        saveButton
      }
      .padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 4)
    }
    .padding(.top, 34)
    .overlay(alignment: .top) {
      // A small handle-like title, centered, in place of a title bar.
      Text(first ? "Perch" : "Settings").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
        .frame(height: 34)
    }
    // A compact panel: the form scrolls inside it instead of the window growing to the height of the screen.
    .frame(width: Self.size.width, height: Self.size.height)
    .background(WindowGlass())
    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
    .onAppear(perform: detect)
    .task { found.v = await Repos.suggest() }
    .task { if !first { newest.v = await Updater.latestVersion() ?? "" } }
  }

  /// A compact panel: the form scrolls inside it instead of the window growing to the height of the screen.
  static var size: NSSize { NSSize(width: 440, height: min((NSScreen.main?.visibleFrame.height ?? 800) - 80, 600)) }

  @ViewBuilder private var saveButton: some View {
    let button = Button(action: save) {
      Text(first ? "Start" : "Save").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).frame(height: 22)
    }
    .keyboardShortcut(.defaultAction).disabled(!ready).controlSize(.large)
    if #available(macOS 26.0, *) { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.borderedProminent) }
  }

  private var hasUpdate: Bool { newest.v.map { Updater.newer($0, than: Updater.current) } ?? false }
  private var updateWords: String {
    if !updating.v.isEmpty { return updating.v }
    guard let n = newest.v else { return "Looking for the latest version" }
    if n.isEmpty { return "Could not reach the download page" }
    return hasUpdate ? "Version \(n) is ready to install" : "You have the latest version"
  }
  /// Asks which version is the latest. With a newer one out, the same button installs it and starts Perch again.
  private func checkUpdate() {
    let install = hasUpdate
    updating.v = install ? "Downloading version \(newest.v ?? "")" : "Looking for the latest version"
    Task { @MainActor in
      if install {
        if case .failed(let why) = await Updater.check(now: true) { updating.v = why; try? await Task.sleep(nanoseconds: 3_000_000_000) }
      } else {
        newest.v = await Updater.latestVersion() ?? ""
      }
      updating.v = ""
    }
  }

  /// A section's name with a small colored tile, the way System Settings does it.
  private func head(_ title: String, _ icon: String, _ tint: Color) -> some View {
    HStack(spacing: 8) {
      Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
        .frame(width: 22, height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.gradient))
      Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
    }
    .padding(.bottom, 2)
  }

  @ViewBuilder private func field(_ label: String, _ hint: String, _ text: Binding<String>) -> some View {
    if page {
      HStack {
        Text(label)
        Spacer(minLength: z(12))
        TextField("", text: text, prompt: Text(hint)).labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(maxWidth: z(360))
      }
    } else {
      TextField(label, text: text, prompt: Text(hint))
    }
  }

  private func addFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
    guard panel.runModal() == .OK else { return }
    for url in panel.urls where !projects.v.contains(where: { $0.folder == url.path }) {
      let guess = Projects.guessCommand(url.path)
      var runs = guess.isEmpty ? [RunOption(name: "Run", command: "")] : [RunOption(name: "Run", command: guess)]
      // In a git checkout: a second way that first takes the newest commits of a branch.
      if !guess.isEmpty, FileManager.default.fileExists(atPath: url.path + "/.git") {
        runs.append(RunOption(name: "Latest", command: "git pull --ff-only origin {branch} && " + guess))
      }
      projects.v.append(Project(name: url.lastPathComponent, folder: url.path, runs: runs))
    }
    // A folder on the Desktop, in Documents or on another disk: say why now, so the macOS question that follows makes sense.
    let picked = panel.urls.map(\.path)
    Task { await Guarded.ask(for: picked) }
  }

  private func note(_ text: String) -> some View {
    Linked(text).font(.system(size: f(11))).foregroundStyle(.secondary).multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Fills in the GitHub name from the GitHub CLI, or says what is missing.
  private func detect() {
    guard Tools.has(Config.gh) else {
      gh.v = "The GitHub CLI is not installed. Install it (brew install gh), then run: gh auth login"
      return
    }
    guard author.v.isEmpty else { return }
    Task { @MainActor in
      let r = await run(Config.gh, ["api", "user", "-q", ".login"], timeout: 20)
      let name = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
      if r.ok, !name.isEmpty { if author.v.isEmpty { author.v = name } }
      else { gh.v = "The GitHub CLI is not signed in. In Terminal, run: gh auth login" }
    }
  }

  private func tour() {
    Task {
      for m in Feel.tour {
        touring.v = m.name
        Feel.play(m)
        try? await Task.sleep(nanoseconds: m == .merged ? 1_600_000_000 : 900_000_000)
      }
      touring.v = ""
    }
  }

  /// A change made on the Connections page takes effect at once. The boxes follow, so Save keeps it.
  private func pickUp() {
    login.v = LoginItem.isOn
    assistant.v = Assistant.current
    token.v = Secret.get("slack-token") ?? ""
    channel.v = UserDefaults.standard.string(forKey: "slackChannel") ?? ""
    channel.v = UserDefaults.standard.string(forKey: "slackChannel") ?? ""
  }

  private func save() {
    let d = UserDefaults.standard
    func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    Repos.save(repos.v)
    d.set(clean(author.v), forKey: "author")
    d.set(clean(reviewer.v), forKey: "reviewer")
    Projects.save(projects.v.filter { !clean($0.name).isEmpty }.map { p in
      var p = p
      p.runs = p.runs.filter { !clean($0.command).isEmpty }.map { RunOption(id: $0.id, name: clean($0.name).isEmpty ? "Run" : clean($0.name), command: clean($0.command)) }
      return p
    })
    d.set(clean(channel.v), forKey: "slackChannel")
    if clean(token.v) != (Secret.get("slack-token") ?? "") { if clean(token.v).isEmpty { Since.clear("slack") } else { Since.mark("slack") } }
    Secret.save("slack-token", clean(token.v))
    // Anything that reaches outside Perch is said first, in a small card, and only then done.
    let (ai, startup) = (assistant.v, login.v)
    Task { @MainActor in
      if let a = ai, a != Assistant.current {
        let ok = await Asking.ask(.ai, key: "ai." + a.rawValue, title: "Let Perch use \(a.name)?",
                                  body: "It runs on this Mac with your own sign-in, to read pull requests and sum them up.",
                                  allow: "Use \(a.name)")
        Assistant.choose(ok ? a : Assistant.current)
      } else if ai == nil { Assistant.choose(nil) }
      if startup, !LoginItem.isOn, Settings.isSetUp {
        let ok = await Asking.ask(.login, title: "Open Perch when you log in?",
                                  body: "It waits in the menu bar from the moment your Mac starts.",
                                  allow: "Turn on", once: false)
        LoginItem.set(ok)
      } else { LoginItem.set(startup) }
      await BuildWay.shared.refresh()
    }
    done()
  }
}

/// A page in the sidebar: a colored square with its icon, and its name. The chosen one is lit in the accent color.
private struct TabRow: View {
  let tab: SetupView.Tab
  let on: Bool
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      HStack(spacing: z(10)) {
        Image(systemName: tab.icon).font(.system(size: z(11.5), weight: .semibold)).foregroundStyle(.white)
          .frame(width: z(24), height: z(24))
          .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(tab.tint.gradient))
          .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
        Text(tab.name).font(.system(size: z(13.5), weight: on ? .semibold : .regular))
          .foregroundStyle(on ? Color.white : Color.primary)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, z(6)).frame(height: z(34))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous)
        .fill(on ? Color.accentColor : Color.primary.opacity(h.v ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { Hover.set(h, $0) }
    .animation(.easeOut(duration: 0.12), value: h.v)
  }
}

/// The sidebar's search: a rounded field with a magnifying glass. Return goes to the first page it finds.
private struct SearchField: View {
  @Binding var text: String
  let submit: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: z(7)) {
      Image(systemName: "magnifyingglass").font(.system(size: z(12.5), weight: .medium)).foregroundStyle(.secondary)
      TextField("", text: $text, prompt: Text("Search settings")).textFieldStyle(.plain).labelsHidden()
        .font(.system(size: z(13.5))).focused($focused).onSubmit(submit)
      if !text.isEmpty {
        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain)
      }
    }
    .padding(.horizontal, z(10)).frame(height: z(32))
    .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Color.primary.opacity(focused ? 0.1 : 0.07)))
    .overlay(RoundedRectangle(cornerRadius: z(10), style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    .contentShape(Rectangle())
    .onTapGesture { focused = true }
  }
}


/// Who Perch works as: the GitHub picture and name at the top of the sidebar. A click goes to where it is set.
private struct AccountRow: View {
  let login: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: z(10)) {
        ZStack {
          Circle().fill(LinearGradient(colors: [Color(red: 0.42, green: 0.78, blue: 0.55), Color(red: 0.25, green: 0.6, blue: 0.45)], startPoint: .top, endPoint: .bottom))
          Text(initials).font(.system(size: z(15), weight: .bold, design: .rounded)).foregroundStyle(.white)
          if !login.isEmpty, let url = URL(string: "https://github.com/\(login).png?size=96") {
            AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
          }
        }
        .frame(width: z(40), height: z(40)).clipShape(Circle())
        VStack(alignment: .leading, spacing: z(1)) {
          Text(login.isEmpty ? "Not set up yet" : login).font(.system(size: z(14), weight: .semibold)).lineLimit(1)
          Text("GitHub account").font(.system(size: z(11.5))).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, z(4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Change it under Repositories")
  }

  private var initials: String { login.isEmpty ? "?" : String(login.prefix(2)).uppercased() }
}

/// The sidebar's glass, the material of System Settings' own sidebar.
private struct SidebarGlass: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    if plainMode { v.wantsLayer = true; v.layer?.backgroundColor = NSColor(white: lightTest ? 0.9 : 0.17, alpha: 1).cgColor; v.state = .inactive; return v }
    v.material = .sidebar; v.blendingMode = .behindWindow; v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// The rows of a card on the Settings page, with a hairline between them.
private struct CardRows: _VariadicView_UnaryViewRoot {
  func body(children: _VariadicView.Children) -> some View {
    let last = children.last?.id
    VStack(spacing: 0) {
      ForEach(children) { c in
        c.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, z(16)).padding(.vertical, z(13))
        if c.id != last { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.leading, z(16)) }
      }
    }
  }
}

/// A switch at the end of its row, with its words at the start.
struct RowSwitch: ToggleStyle {
  func makeBody(configuration c: Configuration) -> some View {
    HStack {
      c.label
      Spacer(minLength: z(12))
      Toggle("", isOn: c.$isOn).labelsHidden().toggleStyle(.switch)
    }
  }
}

/// The word after a flag on the command line, for pictures.
private func argValue(_ flag: String) -> String? {
  let a = CommandLine.arguments
  guard let i = a.firstIndex(of: flag), a.count > i + 1 else { return nil }
  return a[i + 1]
}

/// How big the main window draws everything. It changes the window as you click, with no Save needed.
private struct ZoomRow: View {
  @StateObject private var v = Box(Zoom.s)

  var body: some View {
    HStack(spacing: 10) {
      Text("Size")
      Spacer()
      if abs(v.v - 1) > 0.001 {
        Button("Reset") { Zoom.reset() }.buttonStyle(.link).font(.system(size: 12))
      }
      HStack(spacing: 0) {
        step("textformat.size.smaller", "Smaller (Command-minus)", enabled: Zoom.canShrink) { Zoom.shrink() }
        Text("\(Int((v.v * 100).rounded()))%")
          .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
          .frame(width: 48)
          .contentTransition(.numericText())
        step("textformat.size.larger", "Bigger (Command-plus)", enabled: Zoom.canGrow) { Zoom.grow() }
      }
      .padding(2)
      .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
    .onReceive(NotificationCenter.default.publisher(for: .zoomChanged)) { _ in withAnimation(.snappy) { v.v = Zoom.s } }
  }

  private func step(_ icon: String, _ help: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 11, weight: .semibold))
        .frame(width: 28, height: 22).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(enabled ? .primary : .tertiary).disabled(!enabled).help(help)
  }
}

/// A shortcut drawn as keys, one cap per key, all the same height and type size.
struct KeyCaps: View {
  let keys: [String]
  var body: some View {
    HStack(spacing: 4) {
      ForEach(keys, id: \.self) { key in
        Text(key).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 22)
          .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
      }
    }
  }
}

extension Notification.Name {
  static let settingsTab = Notification.Name("perch.settingsTab")
}
