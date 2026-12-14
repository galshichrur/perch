// Whether the agents on this Mac work the right way with Perch: each has Perch's check among its own tools
// (the check's server itself asks the agent to call it before it says done), and a review that asks for a fix
// goes back to the agent that wrote the change. It is set up in the first minute with the app, or with one
// button on the Finish line, and changed under Settings, Connections. All of it stays on this Mac: Perch
// never writes to a repository and never opens a pull request to set itself up.
import AppKit
import SwiftUI

@MainActor
final class BuildWay: ObservableObject {
  static let shared = BuildWay()

  enum Link: Equatable { case checking, on, off, busy, failed }

  @Published private(set) var agents: [AgentKind: Link] = [:]
  @Published private(set) var back = Settings.relayReviews
  /// The agents on this Mac, turned on in Perch or not, and those Perch can add its check to. Read while refreshing, never while drawing:
  /// the first look for a tool reads the shell's environment.
  @Published private(set) var kinds: [AgentKind] = []
  @Published private(set) var supported: [AgentKind] = []
  /// False until the first look is over, so nothing reads "not set up" before Perch knows.
  @Published private(set) var known = false
  /// True once you closed the strip on the Finish line. It never comes back on its own: the sidebar keeps the count.
  @Published private(set) var stripClosed = UserDefaults.standard.bool(forKey: "buildStripClosed")
  private var last = Date.distantPast
  private var refreshRead = LatestRead()
  private var probes: [AgentKind: LatestRead] = [:]

  /// One connected agent is enough: you connect the ones you use. With only agents Perch cannot add its check to,
  /// the sessions Perch starts carry it, so that counts too.
  var agentsDone: Bool { supported.isEmpty ? kinds.contains(where: \.enabled) : supported.contains { agents[$0] == .on } }

  /// Turns Perch's use of an agent on or off. Off, Perch never looks for its sessions or sends it anything.
  func setEnabled(_ k: AgentKind, _ on: Bool) {
    k.setEnabled(on)
    if !on { Writers.shared.drop(k) }
    objectWillChange.send()
    Feel.play(.step)
  }
  /// Connects every agent Perch can add its check to, and turns on sending reviews back. One press does it all.
  func setUp() async {
    for k in supported where agents[k] != .on { await connect(k) }
    if agentsDone { setBack(true) }
  }

  /// The switch for sending reviews back. It acts at once, wherever it is pressed.
  func setBack(_ on: Bool) {
    guard on != back else { return }
    UserDefaults.standard.set(on, forKey: "relayReviews")
    back = on
    Feel.play(.step)
  }

  func closeStrip() {
    stripClosed = true
    UserDefaults.standard.set(true, forKey: "buildStripClosed")
  }

  /// Looks at the agents on this Mac again, at most once a minute unless forced.
  func refresh(force: Bool = false) async {
    back = Settings.relayReviews
    guard force || Date().timeIntervalSince(last) > 60 else { return }
    last = Date()
    let refresh = refreshRead.begin()
    if demo {
      // The pictures of the app show it set up, the way it looks after the first day.
      // `--undone` shows a Mac where no agent is connected yet.
      let undone = CommandLine.arguments.contains("--undone")
      kinds = [.claude, .codex, .gemini, .copilot]; supported = [.claude, .codex, .gemini]
      agents = [.claude: undone ? .off : .on, .codex: undone ? .off : .on, .gemini: .off]
      back = !undone
      known = true
      return
    }
    kinds = AgentKind.allCases.filter(\.installed)
    supported = PerchToolsInstall.supported
    for k in supported where agents[k] != .busy {
      let probe = probes[k, default: LatestRead()].begin()
      let installed = await PerchToolsInstall.has(k)
      guard refreshRead.owns(refresh) else { return }
      guard probes[k]?.owns(probe) == true else { continue }
      switch installed { case true?: agents[k] = .on; case false?: agents[k] = .off; case nil: agents[k] = .failed }
    }
    known = true
  }

  func connect(_ k: AgentKind) async {
    guard agents[k] != .busy else { return }
    probes[k]?.invalidate()
    agents[k] = .busy
    guard let me = Bundle.main.executablePath, let (path, args) = PerchToolsInstall.command(k, me: me) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == true ? .on : .failed
    if agents[k] == .on { Since.mark("agent." + k.rawValue); Feel.play(.sent) }
  }

  func disconnect(_ k: AgentKind) async {
    guard agents[k] != .busy else { return }
    probes[k]?.invalidate()
    agents[k] = .busy
    guard let (path, args) = PerchToolsInstall.removal(k) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == false ? .off : .failed
    if agents[k] == .off { Since.clear("agent." + k.rawValue) }
  }
}

// MARK: - The one thing to do

/// On the Finish line only while no agent is connected: one line and one button that does all of it. Once an
/// agent is connected, or once you close it, it is gone. The switches stay under Settings, Connections.
struct BuildStrip: View {
  @ObservedObject var way = BuildWay.shared
  @StateObject private var busy = Box(false)

  var body: some View {
    if way.known, !way.agentsDone, !way.stripClosed, !way.supported.isEmpty {
      HStack(spacing: z(12)) {
        HStack(spacing: z(-6)) {
          ForEach(way.supported) { k in AgentGlyph(kind: k, size: z(28)).overlay(RoundedRectangle(cornerRadius: z(8), style: .continuous).strokeBorder(deskColor, lineWidth: 2)) }
        }
        VStack(alignment: .leading, spacing: z(2)) {
          Text("Let your agents check their own work").font(.system(size: Zoom.s * 13, weight: .semibold))
          Text("Adds Perch's check to their tools and sends review fixes back to them. Only on this Mac.")
            .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: z(8))
        if busy.v { ProgressView().controlSize(.small) }
        else {
          Button {
            busy.v = true
            Task { await way.setUp(); busy.v = false }
          } label: {
            Text("Connect").font(.system(size: Zoom.s * 12.5, weight: .bold)).foregroundStyle(.white)
              .padding(.horizontal, z(14)).frame(height: z(28)).background(Capsule().fill(Status.approved.color))
          }
          .buttonStyle(Press())
          .help("Connects " + ListFormatter.localizedString(byJoining: way.supported.map(\.title)) + ". Change it under Settings, Connections")
        }
        IconButton(icon: "xmark", help: "Not now. It stays under Settings, Connections") { way.closeStrip() }
      }
      .padding(.horizontal, z(14)).padding(.vertical, z(12))
      .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
      .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
    }
    EmptyView().task { await way.refresh() }
  }
}
