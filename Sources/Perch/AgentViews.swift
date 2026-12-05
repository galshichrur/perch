// What you see of the agents Perch talks to: a small mark for each agent, the pill that says who wrote a pull
// request, and the card that shows an agent working on it, with its permission asks as plain buttons.
import SwiftUI

extension AgentKind {
  var color: Color {
    switch self {
    case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
    case .codex: return Color(white: 0.9)
    case .gemini: return Color(red: 0.36, green: 0.55, blue: 0.98)
    case .copilot: return Color(red: 0.62, green: 0.48, blue: 0.95)
    case .opencode: return Color(white: 0.6)
    }
  }
  var letter: String {
    switch self {
    case .claude: return "C"
    case .codex: return "X"
    case .gemini: return "G"
    case .copilot: return "P"
    case .opencode: return "O"
    }
  }
}

struct AgentGlyph: View {
  let kind: AgentKind
  var size: CGFloat = 18
  var body: some View {
    Text(kind.letter)
      .font(.system(size: size * 0.55, weight: .heavy, design: .rounded))
      .foregroundStyle(.black.opacity(0.8))
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(kind.color))
  }
}

/// Who wrote the pull request, found on this Mac. A tap sends the newest review back to that session.
struct WriterPill: View {
  @ObservedObject var store: PRStore
  let id: Int
  let session: AgentSession
  var body: some View {
    let pr = store.find(id)
    Button { if let pr { store.relay(pr) } } label: {
      HStack(spacing: z(6)) {
        AgentGlyph(kind: session.kind, size: z(16))
        Text(session.kind.title).font(.system(size: Zoom.s * 12, weight: .semibold))
        if session.live { Circle().fill(Status.waiting.color).frame(width: z(6), height: z(6)) }
      }
      .padding(.horizontal, z(9)).frame(height: z(26))
      .glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .disabled(pr?.status != .blocked)
    .help(pr?.status == .blocked
      ? "Written in the \(session.kind.title) session \"\(session.title)\". Send the review back to it"
      : "Written in the \(session.kind.title) session \"\(session.title)\"" + (session.live ? ", working right now" : ""))
  }
}

/// An agent at work on this pull request, driven by Perch. It folds to one line; open, it shows what the agent
/// says and the steps it takes.
struct AgentCard: View {
  @ObservedObject var run: AgentRun
  @StateObject private var open = Box(false)
  var dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: z(8)) {
      HStack(spacing: z(8)) {
        AgentGlyph(kind: run.kind, size: z(20))
        if run.busy { ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: z(14)) }
        Text(headline).font(.system(size: Zoom.s * 12.5, weight: .semibold)).lineLimit(1)
        Spacer(minLength: z(4))
        if run.busy {
          Button("Stop") { run.stop() }.buttonStyle(.plain).font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary)
        }
        Button { withAnimation(.snappy(duration: 0.2)) { open.v.toggle() } } label: {
          Image(systemName: "chevron.up").rotationEffect(.degrees(open.v ? 180 : 0)).font(.system(size: Zoom.s * 10, weight: .bold))
            .frame(width: z(22), height: z(22)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(open.v ? "Fold" : "Show what it says")
        if !run.busy {
          Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: Zoom.s * 10, weight: .bold)).frame(width: z(22), height: z(22)).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("Hide")
        }
      }
      if let ask = run.ask {
        VStack(alignment: .leading, spacing: z(6)) {
          Text("\(run.kind.title) asks: \(ask.title)").font(.system(size: Zoom.s * 12)).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: z(6)) {
            ForEach(ask.options, id: \.id) { o in
              Button(o.name) { ask.answer(o.id) }
                .buttonStyle(.plain).font(.system(size: Zoom.s * 11.5, weight: .bold))
                .padding(.horizontal, z(10)).frame(height: z(24))
                .background(Capsule().fill(o.allow ? Status.approved.color.opacity(0.9) : Color.primary.opacity(0.1)))
                .foregroundStyle(o.allow ? .white : .primary)
            }
          }
        }
        .padding(z(8)).background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Status.waiting.color.opacity(0.12)))
      }
      if open.v {
        ScrollView {
          VStack(alignment: .leading, spacing: z(4)) {
            ForEach(Array(run.steps.suffix(8).enumerated()), id: \.offset) { _, s in
              Label(s, systemImage: "wrench.and.screwdriver").font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            if !run.said.isEmpty { Text(run.said).font(.system(size: Zoom.s * 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
          }
        }
        .frame(maxHeight: z(180))
      }
    }
    .padding(.horizontal, z(12)).padding(.vertical, z(9))
    .plate(RoundedRectangle(cornerRadius: z(14), style: .continuous), glass: true)
    .padding(.horizontal, z(10))
  }

  private var headline: String {
    switch run.state {
    case .starting: return "Starting \(run.kind.title)"
    case .working: return run.ask != nil ? "\(run.kind.title) needs you" : run.steps.last.map { "\(run.kind.title): \($0)" } ?? "\(run.kind.title) is working on it"
    case .done: return lastLine.map { "\(run.kind.title): \($0)" } ?? "\(run.kind.title) is done"
    case .failed(let why): return why
    case .stopped: return "Stopped"
    }
  }
  private var lastLine: String? {
    run.said.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { String($0.prefix(120)) }
  }
}

/// The agents on this Mac, on the Settings page: which ones Perch can talk to, and a button that gives each of
/// them Perch's check for sessions started in any app.
struct AgentsRows: View {
  @StateObject private var hasTools = Box<[AgentKind: Bool]>([:])
  @StateObject private var adding = Box(false)
  var body: some View {
    let kinds = AgentKind.onMac
    VStack(alignment: .leading, spacing: z(10)) {
      if kinds.isEmpty && !T3.installed {
        Text("No coding agent on this Mac yet. Perch works with Claude Code, Codex, Gemini, Copilot and OpenCode.").foregroundStyle(.secondary)
      }
      ForEach(kinds) { k in
        HStack(spacing: z(10)) {
          AgentGlyph(kind: k, size: z(22))
          VStack(alignment: .leading, spacing: z(1)) {
            Text(k.title).font(.system(size: Zoom.s * 13, weight: .semibold))
            Text(k.adapter != nil && Adapters.npm == nil ? "Needs Node to talk to Perch" : hasTools.v[k] == true ? "Talks to Perch, has Perch's check" : "Talks to Perch")
              .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.approved.color)
        }
      }
      if T3.installed {
        HStack(spacing: z(10)) {
          Image(systemName: "bubble.left.fill").frame(width: z(22))
          VStack(alignment: .leading, spacing: z(1)) {
            Text("T3 Code").font(.system(size: Zoom.s * 13, weight: .semibold))
            Text("Pull requests show a button that opens their chat").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
          }
        }
      }
      if !PerchToolsInstall.supported.isEmpty, PerchToolsInstall.supported.contains(where: { hasTools.v[$0] != true }) {
        // Only the agents whose own tools Perch can add to are named: the others get the check in sessions Perch starts.
        let names = ListFormatter.localizedString(byJoining: PerchToolsInstall.supported.map(\.title))
        Button(adding.v ? "Adding" : "Give \(names) Perch's check") {
          adding.v = true
          Task {
            _ = await PerchToolsInstall.addAll()
            await refresh()
            adding.v = false
            Feel.play(.sent)
          }
        }
        .disabled(adding.v)
        .help("Adds perch_check to the tools of \(names), so each can check its change before it opens a pull request, in any app")
      }
    }
    .task { await refresh() }
  }

  private func refresh() async {
    var out: [AgentKind: Bool] = [:]
    for k in PerchToolsInstall.supported { out[k] = await PerchToolsInstall.has(k) == true }
    hasTools.v = out
  }
}
