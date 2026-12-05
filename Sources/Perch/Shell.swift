// The app's window: a slim list of places at the left, and one thing at the right. The right side is a list
// of rows, or the page of the row you picked, never both. A row is a mark, a title and a time; what else there
// is to know about it is on its page.
import AppKit
import SwiftUI

/// A button that gives a little under the press.
struct Press: ButtonStyle {
  func makeBody(configuration c: Configuration) -> some View {
    c.label.scaleEffect(c.isPressed ? 0.96 : 1).animation(.spring(response: 0.22, dampingFraction: 0.7), value: c.isPressed)
  }
}

/// The one thing to do on a page: big, round, and alone.
struct BigButton: View {
  let title: String
  var icon: String? = nil
  var color: Color? = .accentColor
  var busy = false
  var key: KeyEquivalent? = nil
  let action: () -> Void

  var body: some View {
    let b = Button(action: action) {
      HStack(spacing: z(7)) {
        if busy { ProgressView().controlSize(.small).scaleEffect(0.7) } else if let icon { Image(systemName: icon).font(.system(size: Zoom.s * 12, weight: .bold)) }
        Text(title).font(.system(size: Zoom.s * 14, weight: .semibold))
      }
      .padding(.horizontal, z(20)).frame(height: z(40)).foregroundStyle(color == nil ? Color.primary : Color.white)
      .glass(Capsule(), tint: color, plain: Color.primary.opacity(0.1)).contentShape(Capsule())
    }
    .buttonStyle(Press()).disabled(busy)
    if let key { b.keyboardShortcut(key, modifiers: .command) } else { b }
  }
}

/// One place in the list at the left.
private struct SideRow: View {
  let icon: String
  let title: String
  var count = 0
  var mark: Color? = nil
  let on: Bool
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      HStack(spacing: z(10)) {
        Image(systemName: icon).font(.system(size: Zoom.s * 13, weight: .medium)).frame(width: z(20))
          .foregroundStyle(on ? Color.primary : Color.secondary)
        Text(title).font(.system(size: Zoom.s * 14, weight: on ? .semibold : .medium)).foregroundStyle(on ? Color.primary : Color.primary.opacity(0.8))
        Spacer(minLength: z(4))
        if count > 0 {
          Text("\(count)").font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(mark ?? Color.secondary.opacity(0.7))
        }
      }
      .padding(.horizontal, z(10)).frame(height: z(36))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(on ? 0.1 : h.v ? 0.05 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(Press()).onHover { Hover.set(h, $0) }
  }
}

/// The year in review, as one quiet row: four flat tiles in the colors of its cards, the name, the year.
private struct WrappedRow: View {
  @StateObject private var h = Box(false)

  var body: some View {
    Button { Feel.play(.step); Wrapped.open() } label: {
      HStack(spacing: z(10)) {
        VStack(spacing: z(1.5)) {
          HStack(spacing: z(1.5)) { tile(Paint.purple); tile(Paint.mint) }
          HStack(spacing: z(1.5)) { tile(Paint.coral); tile(Paint.sun) }
        }
        .rotationEffect(.degrees(h.v ? 90 : 0)).animation(.spring(response: 0.45, dampingFraction: 0.7), value: h.v)
        .frame(width: z(20))
        Text("Wrapped").font(.system(size: Zoom.s * 14, weight: .medium)).foregroundStyle(Color.primary.opacity(0.8))
        Spacer(minLength: z(4))
        Text(String(Wrapped.year)).font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Color.secondary.opacity(0.7))
      }
      .padding(.horizontal, z(10)).frame(height: z(36))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(h.v ? 0.05 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(Press()).onHover { Hover.set(h, $0) }.help("Your year in pull requests")
  }

  private func tile(_ c: Color) -> some View { RoundedRectangle(cornerRadius: z(2), style: .continuous).fill(c).frame(width: z(6.5), height: z(6.5)) }
}

/// One thing that runs, in the sidebar: a green dot, its name and its port. A click opens it; the pointer brings the way to stop it.
private struct SideServer: View {
  @ObservedObject var runs: RunStore
  let server: Server
  var project: Project? = nil
  @StateObject private var h = Box(false)

  var body: some View {
    let stopping = runs.stopping.contains(server.root)
    HStack(spacing: z(8)) {
      Circle().fill(stopping ? Color.secondary.opacity(0.5) : Status.approved.color).frame(width: z(7), height: z(7)).frame(width: z(20))
      Text(server.name).font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: z(4))
      if h.v, !stopping {
        Button { runs.stop(server, of: project) } label: {
          Image(systemName: "xmark").font(.system(size: Zoom.s * 8.5, weight: .bold)).foregroundStyle(.secondary)
            .frame(width: z(22), height: z(22)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
        }
        .buttonStyle(.plain).help("Stop")
      } else if let port = server.port {
        Text(":\(String(port))").font(.system(size: Zoom.s * 11.5, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary)
      }
    }
    .padding(.leading, z(10)).padding(.trailing, z(6)).frame(height: z(32))
    .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(h.v ? 0.05 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0, row: true) }
    .onTapGesture { runs.open(server) }
    .help(server.port.map { "Open localhost:\($0)" } ?? server.root)
  }
}

/// A project in the sidebar: its name, and a small mark that starts it. What it runs stands under it.
private struct SideProject: View {
  @ObservedObject var runs: RunStore
  let project: Project

  var body: some View {
    let up = runs.servers[project.id] ?? []
    let job = runs.jobs[project.id]
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: z(8)) {
        Text(project.name).font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: z(4))
        if job != nil {
          ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: z(16), height: z(14))
          Button { runs.cancel(project) } label: {
            Image(systemName: "xmark").font(.system(size: Zoom.s * 8.5, weight: .bold)).foregroundStyle(.secondary)
              .frame(width: z(22), height: z(22)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
          }
          .buttonStyle(.plain).help("Give up on this run")
        } else if !project.runs.isEmpty { RunButton(store: runs, project: project, side: true) }
      }
      .padding(.leading, z(10)).padding(.trailing, z(6)).frame(height: z(30))
      .help(job.map { $0.stage.isEmpty ? "Starting" : $0.stage } ?? (runs.failed.contains(project.id) ? "The last start brought nothing up" : project.name))
      ForEach(up) { s in SideServer(runs: runs, server: s, project: project) }
    }
    .padding(.bottom, z(up.isEmpty ? 0 : 6))
  }
}

/// What runs on this Mac, at the foot of the sidebar: every project, and under it what it has up.
private struct SideServers: View {
  @ObservedObject var runs: RunStore

  var body: some View {
    VStack(alignment: .leading, spacing: z(2)) {
      Text("Servers").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.tertiary).padding(.leading, z(10)).padding(.bottom, z(2))
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: z(2)) {
          ForEach(runs.projects) { p in SideProject(runs: runs, project: p) }
          ForEach(runs.others) { s in SideServer(runs: runs, server: s) }
        }
      }
      .frame(maxHeight: z(300)).fixedSize(horizontal: false, vertical: true)
    }
    .padding(.bottom, z(4))
  }
}

/// In the sidebar until building with agents is set up: how far along, and a click to the page that sets it up.
private struct SetupRow: View {
  @ObservedObject private var way = BuildWay.shared
  @StateObject private var h = Box(false)
  let on: Bool
  let go: () -> Void
  var body: some View {
    // Gone once all is set up. It stays while you are on its page, so the page never loses its own row.
    if way.known, !way.complete || on {
      Button(action: go) {
        HStack(spacing: z(10)) {
          ZStack {
            if way.complete {
              Image(systemName: "checkmark.circle.fill").font(.system(size: z(16))).foregroundStyle(Status.approved.color)
            } else {
              Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
              Circle().trim(from: 0, to: CGFloat(way.done) / 2).stroke(Status.approved.color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            }
          }
          .frame(width: z(16), height: z(16)).frame(width: z(20))
          Text("Build setup").font(.system(size: Zoom.s * 14, weight: on ? .semibold : .medium)).foregroundStyle(Color.primary.opacity(on ? 1 : 0.8))
          Spacer(minLength: z(4))
          if !way.complete { Text("\(way.done)/2").font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, z(10)).frame(height: z(36))
        .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(on ? 0.09 : h.v ? 0.05 : 0)))
        .contentShape(Rectangle())
      }
      .buttonStyle(Press()).onHover { Hover.set(h, $0) }
      .help("What your agents need so their work comes back checked")
    }
  }
}

struct Sidebar: View {
  @ObservedObject var runs: RunStore
  @ObservedObject var store: PRStore
  @ObservedObject var nav: Nav

  var body: some View {
    let waiting = store.asks.filter { $0.ask?.yours == true }.count
    VStack(alignment: .leading, spacing: z(2)) {
      Color.clear.frame(height: titleBarHeight + z(6)).background(WindowDragArea())
      row(.finish, "flag.checkered", "Finish line", finishCount, finishCount > 0 ? Status.approved.color : nil)
      row(.mine, "arrow.triangle.pull", "My PRs", store.prs.count, nil)
      row(.review, "eye", "Review", waiting, waiting > 0 ? Ask.new.color : nil)
      row(.team, "person.2", "Team", store.team.count, nil)
      SetupRow(on: nav.side == .build) { go(.build) }.padding(.top, z(14))
      WrappedRow().padding(.top, z(14))
      Spacer(minLength: z(8)).background(WindowDragArea())
      if !runs.projects.isEmpty || !runs.others.isEmpty { SideServers(runs: runs) }
      HStack(spacing: z(6)) {
        if T3.installed || demo { tool("person.2", "Agents: what each chat's helpers were told, and what came of it", on: nav.side == .agents) { go(.agents) } }
        tool("arrow.clockwise", "Refresh", spin: store.loading) { Task { await store.refresh() } }
        tool("gearshape", "Settings") { NotificationCenter.default.post(name: .openSettings, object: nil) }
        Spacer()
      }
      .padding(.horizontal, z(6)).padding(.top, z(4)).padding(.bottom, z(12))
    }
    .padding(.horizontal, z(10))
  }

  /// Changes that need a decision from you now: land, look, send back or close.
  private var finishCount: Int {
    (store.prs + store.asks).filter { !store.merged.contains($0.id) && store.pile($0).0 != .waiting }.count + LocalWorks.shared.items.filter { $0.kind == .ready }.count
  }

  private func go(_ side: Side) {
    if nav.side != side { Feel.play(.step) }
    if side == .team { store.openTeam() }
    // Moving between pages is done many times a day, so it is instant: no fade, no slide.
    nav.opened = nil; nav.clash = nil; nav.side = side
  }

  private func row(_ side: Side, _ icon: String, _ title: String, _ count: Int, _ mark: Color?) -> some View {
    SideRow(icon: icon, title: title, count: count, mark: mark, on: nav.side == side) { go(side) }
  }

  private func tool(_ icon: String, _ help: String, on: Bool = false, spin: Bool = false, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: Zoom.s * 12, weight: .medium))
        .rotationEffect(.degrees(spin ? 360 : 0))
        .animation(spin ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spin)
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .frame(width: z(30), height: z(30))
        .background(RoundedRectangle(cornerRadius: z(8), style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0)))
        .contentShape(Rectangle())
    }
    .buttonStyle(Press()).help(help)
  }
}

/// The name of the list you are on, big, with the one control it may need at its right.
private struct ListTitle<Tools: View>: View {
  let title: String
  @ViewBuilder var tools: Tools
  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title).font(.system(size: Zoom.s * 28, weight: .bold, design: .rounded))
      Spacer()
      tools
    }
    .padding(.horizontal, z(20)).padding(.bottom, z(14))
  }
}

/// How far the build setup is, at the right of its title.
private struct BuildCount: View {
  @ObservedObject private var way = BuildWay.shared
  var body: some View {
    if way.known {
      Text(way.complete ? "All set up" : "\(way.done) of 2 done").font(.system(size: Zoom.s * 13, weight: .semibold))
        .foregroundStyle(way.complete ? Status.approved.color : Color.secondary)
    }
  }
}

struct Desk: View {
  @ObservedObject var runs: RunStore
  let prs: PRStore
  @ObservedObject var nav: Nav
  @ObservedObject var crews: Crews

  /// What is open over the list, if anything. It takes the list's place at once.
  private var page: String? {
    if let c = nav.clash { return "clash\(c)" }
    if let o = nav.opened { return "pr\(o.id)" }
    return nil
  }

  var body: some View {
    HStack(spacing: 0) {
      Sidebar(runs: runs, store: prs, nav: nav).frame(width: z(212))
      Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1)
      ZStack(alignment: .top) {
        // The list stays alive under an open page, so the way back is instant and lands where you were.
        home.opacity(page == nil ? 1 : 0).allowsHitTesting(page == nil)
        if page != nil { opened }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// One of the lists, in a width that reads well, with air around it.
  private var home: some View {
    VStack(spacing: 0) {
      Color.clear.frame(height: titleBarHeight).background(WindowDragArea())
      Group {
        switch nav.side {
        case .agents:
          HStack(spacing: 0) {
            VStack(spacing: 0) {
              ListTitle(title: "Agents") { EmptyView() }
              AgentsPage(store: prs, crews: crews, pages: prs.pages, roomy: false)
            }
            .frame(width: z(440))
            Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1)
            if let a = crews.picked, let c = crews.crew {
              AgentPane(agent: a, crew: c, store: prs, pages: prs.pages, text: crews.texts[a.id]).id(a.id)
            } else {
              Text("Pick an agent").font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
        case .finish:
          column { ListTitle(title: "Finish line") { if Repos.many { RepoMenu(store: prs, nav: nav) } }; FinishLine(store: prs, nav: nav) }
        case .build:
          column {
            ListTitle(title: "Build setup") { BuildCount() }
            ScrollView { BuildPage().padding(.horizontal, z(20)).padding(.bottom, z(30)) }.background(QuietScroller())
          }
        default:
          column {
            ListTitle(title: nav.side == .team ? "Team" : nav.side == .review ? "Review" : "My PRs") { if Repos.many { RepoMenu(store: prs, nav: nav) } }
            PRList(store: prs, nav: nav, review: nav.side == .review, team: nav.side == .team, calm: true)
          }
        }
      }
      PRFooter(store: prs, quiet: true)
    }
  }

  private func column<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(spacing: 0, content: content)
      .frame(maxWidth: z(820)).padding(.top, z(10))
      .frame(maxWidth: .infinity)
  }

  /// The page of what you picked. It takes the place of the list, and its bar holds the way back.
  private var opened: some View {
    VStack(spacing: 0) {
      HStack {
        if let c = nav.clash { ClashBar(store: prs, id: c) }
        else if let o = nav.opened { DetailBar(store: prs, pages: prs.pages, opened: o) }
      }
      .padding(.horizontal, z(14)).frame(maxWidth: .infinity).frame(height: titleBarHeight + z(8)).background(WindowDragArea())
      Group {
        if let c = nav.clash { ClashPage(store: prs, clashes: prs.clashPage, id: c).id(c) }
        else if let o = nav.opened { DetailView(store: prs, opened: o).id(o.id) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      PRFooter(store: prs, quiet: true)
    }
    .background(deskColor)
  }
}
