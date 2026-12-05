// How to build with agents, and how far this Mac is set up for it. You build wherever you like: T3 Code, Orca,
// a terminal. Perch talks to the agents themselves, so no app has to be connected. Everything here stays on
// this Mac: Perch never writes to a repository and never opens a pull request to set itself up. Two things make every
// agent there work the right way: 1. the agent has Perch's check among its own tools, and the check's server
// itself asks the agent to call it before it says done, 2. a review that asks for a fix goes back to the agent
// that wrote the change.
import AppKit
import SwiftUI

@MainActor
final class BuildWay: ObservableObject {
  static let shared = BuildWay()

  enum Link: Equatable { case checking, on, off, busy, failed }

  @Published private(set) var agents: [AgentKind: Link] = [:]
  @Published private(set) var back = Settings.relayReviews
  /// The agents on this Mac, and those Perch can add its check to. Read while refreshing, never while drawing:
  /// the first look for a tool reads the shell's environment.
  @Published private(set) var kinds: [AgentKind] = []
  @Published private(set) var supported: [AgentKind] = []
  /// False until the first look is over, so nothing reads "not set up" before Perch knows.
  @Published private(set) var known = false
  /// True once you closed the strip on the Finish line. It never comes back on its own: the sidebar keeps the count.
  @Published private(set) var stripClosed = UserDefaults.standard.bool(forKey: "buildStripClosed")
  private var last = Date.distantPast

  /// One connected agent is enough: you connect the ones you use. With only agents Perch cannot add its check to,
  /// the sessions Perch starts carry it, so that counts too.
  var agentsDone: Bool { supported.isEmpty ? !kinds.isEmpty : supported.contains { agents[$0] == .on } }
  var steps: [Bool] { [agentsDone, back] }
  var done: Int { steps.filter { $0 }.count }
  var complete: Bool { done == steps.count }

  /// The one thing to do next, in a few words, or nil when all is set.
  var next: String? {
    if !agentsDone { return "Connect the agent you build with, so it checks its own work" }
    if !back { return "Turn on sending fixes back to the agent" }
    return nil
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
    if demo {
      // The pictures of the app show it set up, the way it looks after the first day.
      // `--undone` shows the first day instead: nothing connected yet.
      let undone = CommandLine.arguments.contains("--undone")
      kinds = [.claude, .codex, .gemini]; supported = kinds
      agents = [.claude: undone ? .off : .on, .codex: undone ? .off : .on, .gemini: .off]
      back = !undone
      known = true
      return
    }
    kinds = AgentKind.onMac
    supported = PerchToolsInstall.supported
    for k in supported where agents[k] != .busy {
      switch await PerchToolsInstall.has(k) { case true?: agents[k] = .on; case false?: agents[k] = .off; case nil: agents[k] = .failed }
    }
    known = true
  }

  func connect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let me = Bundle.main.executablePath, let (path, args) = PerchToolsInstall.command(k, me: me) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == true ? .on : .failed
    if agents[k] == .on { Since.mark("agent." + k.rawValue); Feel.play(.sent) }
  }

  func disconnect(_ k: AgentKind) async {
    agents[k] = .busy
    guard let (path, args) = PerchToolsInstall.removal(k) else { agents[k] = .failed; return }
    _ = await run(path, args, timeout: 60, mergeErr: true)
    agents[k] = await PerchToolsInstall.has(k) == false ? .off : .failed
    if agents[k] == .off { Since.clear("agent." + k.rawValue) }
  }
}

// MARK: - The picture

/// The loop, as four stops: you build in your own app, the agent checks itself, you decide on the Finish line,
/// and a fix goes back to the agent that wrote it. A stop is lit when what it needs is set up.
struct BuildLoop: View {
  @ObservedObject var way: BuildWay
  var big = true

  private struct Stop: Identifiable { let id: Int; let icon: String; let title: String; let words: String; let tint: Color; let lit: Bool }

  private var stops: [Stop] {
    [Stop(id: 0, icon: "hammer.fill", title: "You build", words: "", tint: .accentColor, lit: true),
     Stop(id: 1, icon: "checkmark.shield.fill", title: "It checks itself", words: "Before it says done", tint: Status.approved.color, lit: way.agentsDone),
     Stop(id: 2, icon: "flag.checkered", title: "You decide", words: "On the Finish line", tint: Ask.new.color, lit: true),
     Stop(id: 3, icon: "arrow.uturn.backward", title: "A fix goes back", words: "Up to 3 rounds", tint: Color(red: 0.94, green: 0.73, blue: 0.24), lit: way.back)]
  }

  var body: some View {
    VStack(spacing: z(6)) {
      stations
      if big { ret }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("How you build: \(way.done) of 2 steps set up")
  }

  /// The way back under the stops: from the last stop to the first, so the four read as a loop.
  private var ret: some View {
    let lit = way.back, tint = stops[3].tint, gap = z(40)
    return GeometryReader { g in
      let sw = (g.size.width - 3 * gap) / 4, x1 = sw / 2, x4 = g.size.width - sw / 2, y = g.size.height - 2, r = z(8)
      Path { p in
        p.move(to: CGPoint(x: x4, y: 0))
        p.addLine(to: CGPoint(x: x4, y: y - r))
        p.addQuadCurve(to: CGPoint(x: x4 - r, y: y), control: CGPoint(x: x4, y: y))
        p.addLine(to: CGPoint(x: x1 + r, y: y))
        p.addQuadCurve(to: CGPoint(x: x1, y: y - r), control: CGPoint(x: x1, y: y))
        p.addLine(to: CGPoint(x: x1, y: z(5)))
        p.move(to: CGPoint(x: x1 - z(4), y: z(9)))
        p.addLine(to: CGPoint(x: x1, y: z(4)))
        p.addLine(to: CGPoint(x: x1 + z(4), y: z(9)))
      }
      .stroke(lit ? tint.opacity(0.65) : Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: lit ? [] : [3, 4]))
    }
    .frame(height: z(22))
  }

  /// Where you build, as the apps' own marks: the loop is the same in each.
  private var apps: some View {
    HStack(spacing: z(7)) {
      ForEach([Mark.t3, .orca, .terminal], id: \.self) { m in
        MarkView(mark: m, size: z(15)).foregroundStyle(Color.primary.opacity(0.7)).help(m.name)
      }
    }
    .frame(height: z(16))
  }

  private var stations: some View {
    let d = big ? z(48) : z(26)
    return HStack(alignment: .top, spacing: 0) {
      ForEach(stops) { s in
        VStack(spacing: z(8)) {
          ZStack {
            Circle().fill(s.lit ? s.tint.opacity(0.16) : Color.primary.opacity(0.05))
            Circle().strokeBorder(s.lit ? s.tint.opacity(0.7) : Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: big ? 1.5 : 1, dash: s.lit ? [] : [3, 3]))
            Image(systemName: s.icon).font(.system(size: d * 0.38, weight: .semibold)).foregroundStyle(s.lit ? s.tint : Color.secondary)
          }
          .frame(width: d, height: d)
          .overlay(alignment: .bottomTrailing) {
            if big, s.lit, s.id == 1 || s.id == 3 {
              Image(systemName: "checkmark.circle.fill").font(.system(size: z(15))).foregroundStyle(Status.approved.color)
                .background(Circle().fill(deskColor).padding(z(1))).offset(x: z(3), y: z(3))
            }
          }
          if big {
            VStack(spacing: z(4)) {
              Text(s.title).font(.system(size: Zoom.s * 13, weight: .semibold)).foregroundStyle(s.lit ? Color.primary : Color.secondary)
              if s.id == 0 { apps } else {
                Text(s.lit ? s.words : "Not set up").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).frame(height: z(16))
              }
            }
          }
        }
        .frame(maxWidth: big ? .infinity : nil)
        if s.id < 3 {
          let next = stops[s.id + 1]
          Capsule().fill(s.lit && next.lit ? Status.approved.color.opacity(0.55) : Color.primary.opacity(0.12))
            .frame(width: big ? z(40) : z(10), height: big ? 2 : 1.5)
            .padding(.top, d / 2 - 1)
        }
      }
    }
  }
}

/// On the Finish line until you close it: the loop in small, how far along you are and the one step left. Once
/// all is set it says so, and Done takes it away for good.
struct BuildStrip: View {
  @ObservedObject var way = BuildWay.shared
  var open: () -> Void = {}

  var body: some View {
    if way.known, !way.stripClosed {
      HStack(spacing: z(14)) {
        Button(action: open) {
          HStack(spacing: z(14)) {
            if way.complete {
              Image(systemName: "checkmark.circle.fill").font(.system(size: z(26))).foregroundStyle(Status.approved.color)
            } else {
              BuildLoop(way: way, big: false)
            }
            VStack(alignment: .leading, spacing: z(2)) {
              Text(way.complete ? "Build setup is done" : "Build setup: \(way.done) of 2").font(.system(size: Zoom.s * 13, weight: .semibold))
              Text(way.next ?? "Agents check their work, and fixes go back to them").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: z(8))
            if !way.complete {
              Text("Set up").font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                .padding(.horizontal, z(12)).frame(height: z(28))
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        if way.complete {
          Button("Done") { withAnimation(.easeOut(duration: 0.2)) { way.closeStrip() } }
            .font(.system(size: Zoom.s * 12.5, weight: .semibold)).buttonStyle(.plain).foregroundStyle(Status.approved.color)
            .padding(.horizontal, z(12)).frame(height: z(28))
            .background(Capsule().fill(Status.approved.color.opacity(0.14)))
        } else {
          IconButton(icon: "xmark", help: "Close. Build setup stays in the sidebar") {
            withAnimation(.easeOut(duration: 0.2)) { way.closeStrip() }
          }
        }
      }
      .padding(.horizontal, z(14)).padding(.vertical, z(12))
      .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
      .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
      .transition(.opacity)
    }
    EmptyView().task { await way.refresh() }
  }
}

// MARK: - The page

/// Build setup, a page of the main window: the loop, then its two parts. Each part is one card with its state
/// at the left and what you can do at the right. A switch or a button acts at once.
struct BuildPage: View {
  @ObservedObject var way = BuildWay.shared

  var body: some View {
    VStack(alignment: .leading, spacing: z(12)) {
      BuildLoop(way: way).padding(.vertical, z(18)).padding(.horizontal, z(10))
        .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
        .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        .padding(.bottom, z(6))
      part(1, "Agents check their work", "Connect the ones you build with. Nothing leaves this Mac", done: way.agentsDone) {
        Button("Manage") { SetupView.open(.connections) }.help("Every connection, in Settings")
      } content: { agentChips }
      part(2, "Fixes go back to the agent", "Up to 3 rounds, then Perch asks you", done: way.back) {
        Toggle("", isOn: Binding(get: { way.back }, set: { way.setBack($0) })).labelsHidden().toggleStyle(.switch)
      } content: { EmptyView() }
    }
    .task { await way.refresh(force: true) }
  }

  /// The agents on this Mac as tiles. A tile that is not connected is a button: one press connects it.
  @ViewBuilder private var agentChips: some View {
    if way.known, way.kinds.isEmpty {
      Text("No coding agent on this Mac yet.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
    } else {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: z(230)), spacing: z(8))], alignment: .leading, spacing: z(8)) {
        ForEach(way.kinds) { k in
          let link = way.agents[k], can = way.supported.contains(k)
          let on = !can || link == .on
          Button { if can, link == .off || link == .failed { Task { await way.connect(k) } } } label: {
            HStack(spacing: z(10)) {
              AgentGlyph(kind: k, size: z(26))
              Text(k.title).font(.system(size: Zoom.s * 13.5, weight: .semibold)).lineLimit(1).fixedSize()
              Spacer(minLength: z(4))
              if on { Image(systemName: "checkmark.circle.fill").font(.system(size: Zoom.s * 15)).foregroundStyle(Status.approved.color) }
              else if link == .off || link == .failed {
                Text(link == .failed ? "Try again" : "Connect").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(Color.accentColor).fixedSize()
                  .padding(.horizontal, z(10)).frame(height: z(24)).background(Capsule().fill(Color.accentColor.opacity(0.14)))
              } else { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, z(10)).frame(height: z(46))
            .background(RoundedRectangle(cornerRadius: z(10), style: .continuous).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
          }
          .buttonStyle(Press()).allowsHitTesting(!on)
          .help(!can ? "Gets the check in the sessions Perch starts" : on ? "Connected. Disconnect it under Manage" : "Adds Perch's check to its tools")
          .accessibilityLabel("\(k.title), \(on ? "connected" : "not connected")")
        }
      }
    }
  }

  private func part<T: View, C: View>(_ n: Int, _ title: String, _ hint: String, done: Bool,
                                      @ViewBuilder tools: () -> T, @ViewBuilder content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: z(14)) {
      HStack(spacing: z(12)) {
        ZStack {
          Circle().fill(done ? Status.approved.color : Color.primary.opacity(0.08))
          if done { Image(systemName: "checkmark").font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(.white) }
          else { Text("\(n)").font(.system(size: Zoom.s * 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary) }
        }
        .frame(width: z(24), height: z(24))
        VStack(alignment: .leading, spacing: z(1)) {
          Text(title).font(.system(size: Zoom.s * 15, weight: .semibold))
          Text(hint).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
        }
        Spacer(minLength: z(8))
        tools()
      }
      content()
    }
    .padding(z(16)).frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
    .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
  }
}
