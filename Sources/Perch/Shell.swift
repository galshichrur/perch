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
  var key: String? = nil
  let action: () -> Void
  @StateObject private var h = Box(false)
  @ObservedObject private var hints = KeyHints.shared

  var body: some View {
    Button(action: action) {
      HStack(spacing: z(10)) {
        Image(systemName: icon).font(.system(size: Zoom.s * 13, weight: .medium)).frame(width: z(20))
          .foregroundStyle(on ? Color.primary : Color.secondary)
        Text(title).font(.system(size: Zoom.s * 14, weight: on ? .semibold : .medium)).foregroundStyle(on ? Color.primary : Color.primary.opacity(0.8))
        Spacer(minLength: z(4))
        if hints.showing, let key { KeyCap(keys: key) }
        else if count > 0 {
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

/// The small round mark at the end of a server row: stop, play or give up. Quiet until the pointer is on it.
private struct SideMark: View {
  let icon: String
  let help: String
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: Zoom.s * 8.5, weight: .bold)).foregroundStyle(.secondary)
        .frame(width: z(22), height: z(22)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
    }
    .buttonStyle(.plain).help(help)
  }
}

/// Where a project or server stands, in the icon slot the tabs use: green and glowing when up,
/// a spinner while it starts, orange when the last start failed, an empty ring when it is off.
private struct SideDot: View {
  enum State { case up, stopping, starting, failed, off }
  let state: State
  var body: some View {
    Group {
      switch state {
      case .starting: ProgressView().controlSize(.small).scaleEffect(0.55)
      case .off: Circle().strokeBorder(Color.secondary.opacity(0.55), lineWidth: z(1.5)).frame(width: z(8), height: z(8))
      case .stopping: Circle().fill(Color.secondary.opacity(0.5)).frame(width: z(8), height: z(8))
      case .failed: Circle().fill(Paint.coral).frame(width: z(8), height: z(8))
      case .up:
        Circle().fill(Status.approved.color).frame(width: z(8), height: z(8))
          .background(Circle().fill(Status.approved.color.opacity(0.22)).frame(width: z(16), height: z(16)))
      }
    }
    .frame(width: z(20), height: z(20))
  }
}

/// The port, as a small rounded tag at the end of the row.
private struct PortTag: View {
  let port: Int
  var body: some View {
    Text(":\(String(port))").font(.system(size: Zoom.s * 11, weight: .medium, design: .rounded).monospacedDigit())
      .foregroundStyle(.secondary)
      .padding(.horizontal, z(6)).frame(height: z(18))
      .background(Capsule().fill(Color.primary.opacity(0.06)))
  }
}

/// One thing that runs, in the sidebar. Under a project it is indented with a small dot; on its own it is a full row.
/// A click opens it; the pointer brings the way to stop it.
private struct SideServer: View {
  @ObservedObject var runs: RunStore
  let server: Server
  var project: Project? = nil
  @StateObject private var h = Box(false)

  var body: some View {
    let stopping = runs.stopping.contains(server.root)
    let nested = project != nil
    HStack(spacing: z(10)) {
      if nested {
        Circle().fill(stopping ? Color.secondary.opacity(0.5) : Status.approved.color).frame(width: z(5), height: z(5)).frame(width: z(20))
      } else {
        SideDot(state: stopping ? .stopping : .up)
      }
      Text(server.name).font(.system(size: Zoom.s * (nested ? 12.5 : 14), weight: .medium)).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(nested ? Color.secondary : Color.primary.opacity(0.8))
      Spacer(minLength: z(4))
      if h.v, !stopping { SideMark(icon: "stop.fill", help: "Stop") { runs.stop(server, of: project) } }
      else if let port = server.port { PortTag(port: port) }
    }
    .padding(.leading, z(10)).padding(.trailing, z(7)).frame(height: z(nested ? 28 : 36))
    .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(h.v ? 0.05 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0, row: true) }
    .onTapGesture { runs.open(server) }
    .help(server.port.map { "Open localhost:\($0)" } ?? server.root)
  }
}

/// A project in the sidebar, as a row like the tabs: a dot for where it stands, its name, and the way to start it
/// when the pointer is on it. With one thing up, the row is that thing: a click opens it. More than one stand under it.
private struct SideProject: View {
  @ObservedObject var runs: RunStore
  let project: Project
  @StateObject private var h = Box(false)

  var body: some View {
    let up = runs.servers[project.id] ?? []
    let job = runs.jobs[project.id]
    let one = up.count == 1 ? up[0] : nil
    let stopping = one.map { runs.stopping.contains($0.root) } ?? false
    let state: SideDot.State = job != nil ? .starting : stopping ? .stopping : !up.isEmpty ? .up : runs.failed.contains(project.id) ? .failed : .off
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: z(10)) {
        SideDot(state: state)
        Text(project.name).font(.system(size: Zoom.s * 14, weight: .medium)).lineLimit(1)
          .foregroundStyle(up.isEmpty && job == nil ? Color.secondary : Color.primary.opacity(0.8))
        Spacer(minLength: z(4))
        if job != nil {
          SideMark(icon: "xmark", help: "Give up on this run") { runs.cancel(project) }
        } else if let one {
          if h.v, !stopping { SideMark(icon: "stop.fill", help: "Stop") { runs.stop(one, of: project) } }
          else if let port = one.port { PortTag(port: port) }
        } else if up.isEmpty, !project.runs.isEmpty {
          // Kept in place while hidden, so its menu of ways to run stays open after the pointer leaves.
          RunButton(store: runs, project: project, side: true).opacity(h.v ? 1 : 0)
        }
      }
      .padding(.leading, z(10)).padding(.trailing, z(7)).frame(height: z(36))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(h.v && one != nil ? 0.05 : 0)))
      .contentShape(Rectangle())
      .onHover { Hover.set(h, $0, row: true) }
      .onTapGesture { if let one { runs.open(one) } }
      .help(job.map { $0.stage.isEmpty ? "Starting" : $0.stage }
        ?? one.flatMap { $0.port.map { "Open localhost:\($0)" } }
        ?? (runs.failed.contains(project.id) ? "The last start brought nothing up" : project.name))
      if up.count > 1 { ForEach(up) { s in SideServer(runs: runs, server: s, project: project) } }
    }
  }
}

/// What runs on this Mac, at the foot of the sidebar: every project, and under it what it has up.
private struct SideServers: View {
  @ObservedObject var runs: RunStore

  var body: some View {
    VStack(alignment: .leading, spacing: z(2)) {
      Text("Servers").font(.system(size: Zoom.s * 12, weight: .semibold)).foregroundStyle(.tertiary).padding(.leading, z(10)).padding(.bottom, z(2))
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: z(2)) {
          ForEach(runs.projects) { p in SideProject(runs: runs, project: p) }
          ForEach(runs.others) { s in SideServer(runs: runs, server: s) }
        }
      }
      .frame(maxHeight: z(300)).fixedSize(horizontal: false, vertical: true)
    }
    .padding(.bottom, z(8))
  }
}

struct Sidebar: View {
  @ObservedObject var runs: RunStore
  @ObservedObject var store: PRStore
  let nav: Nav
  @ObservedObject private var listNav: ListNav

  init(runs: RunStore, store: PRStore, nav: Nav) {
    self.runs = runs; self.store = store; self.nav = nav
    self._listNav = ObservedObject(wrappedValue: nav.list)
  }

  var body: some View {
    let waiting = store.asks.filter { $0.ask?.yours == true }.count
    VStack(alignment: .leading, spacing: z(2)) {
      Color.clear.frame(height: titleBarHeight + z(6)).background(WindowDragArea())
      row(.finish, "flag.checkered", "Finish line", finishCount, finishCount > 0 ? Status.approved.color : nil, "⌘1")
      row(.mine, "arrow.triangle.pull", "My PRs", store.prs.count, nil, "⌘2")
      row(.review, "eye", "Review", waiting, waiting > 0 ? Ask.new.color : nil, "⌘3")
      row(.team, "person.2", "Team", store.team.count, nil, "⌘4")
      if T3.installed || demo { row(.agents, "person.2.badge.gearshape", "Agents", 0, nil, "⌘5") }
      WrappedRow().padding(.top, z(14))
      Spacer(minLength: z(8)).background(WindowDragArea())
      SideUsage()
      if !runs.projects.isEmpty || !runs.others.isEmpty { SideServers(runs: runs) }
      // Settings at the foot, as a row like the tabs: easy to see, never in the way of the lists.
      SideRow(icon: "gearshape", title: "Settings", on: false, key: "⌘,") { NotificationCenter.default.post(name: .openSettings, object: nil) }
        .padding(.bottom, z(10))
    }
    .padding(.horizontal, z(10))
  }

  /// Changes that need a decision from you now: land, look, send back or close.
  private var finishCount: Int {
    (store.prs + store.asks).filter { !store.merged.contains($0.id) && store.pile($0).0 != .waiting }.count + LocalWorks.shared.items.filter { $0.kind == .ready }.count
  }

  private func go(_ side: Side) { store.show(side) }

  private func row(_ side: Side, _ icon: String, _ title: String, _ count: Int, _ mark: Color?, _ key: String) -> some View {
    SideRow(icon: icon, title: title, count: count, mark: mark, on: listNav.side == side, key: key) { go(side) }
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

struct Desk: View {
  let runs: RunStore
  let prs: PRStore
  @ObservedObject var nav: Nav
  let crews: Crews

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
        // The list stays alive under an open page, isolated to `nav.list` so opening/closing a PR never re-evaluates it.
        DeskHome(prs: prs, nav: nav, listNav: nav.list, crews: crews)
          .opacity(page == nil ? 1 : 0).allowsHitTesting(page == nil)
        if page != nil { opened }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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

/// Isolated Desk list home observing only `ListNav` so `nav.opened` changes never re-render the hidden list.
private struct DeskHome: View {
  let prs: PRStore
  let nav: Nav
  @ObservedObject var listNav: ListNav
  let crews: Crews

  var body: some View {
    VStack(spacing: 0) {
      Color.clear.frame(height: titleBarHeight).background(WindowDragArea())
      Group {
        switch listNav.side {
        case .agents:
          DeskAgents(prs: prs, crews: crews)
        case .finish:
          column { ListTitle(title: "Finish line") { if Repos.many { RepoMenu(store: prs, nav: nav) } }; FinishLine(store: prs, nav: nav) }
        default:
          column {
            ListTitle(title: listNav.side == .team ? "Team" : listNav.side == .review ? "Review" : "My PRs") { if Repos.many { RepoMenu(store: prs, nav: nav) } }
            PRList(store: prs, nav: nav, review: listNav.side == .review, team: listNav.side == .team, calm: true)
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
}

/// Isolated Agents split view so `Crews` updates only re-render when the Agents tab is actually displayed.
private struct DeskAgents: View {
  let prs: PRStore
  @ObservedObject var crews: Crews

  var body: some View {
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
  }
}
