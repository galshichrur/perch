// The Agents page: for each T3 Code chat, the agents it started, the brief each one got, what it reported,
// and what happened to its pull request since. It shows only in a window with room for it, such as full screen.
// T3 Code keeps all of it on this Mac. Perch reads it and never writes it.
import SQLite3
import SwiftUI

struct Agent: Identifiable, Equatable {
  enum State { case working, done, failed, stopped }
  struct Ref: Equatable, Hashable { let repo: String; let number: Int }
  let id: String
  let title: String
  let model: String
  let state: State
  let started: Date
  let ended: Date?
  let prs: [Ref]

  /// "6 min", "1 h 20 min". For an agent that still works, the time so far.
  var took: String {
    let s = max(0, Int((ended ?? Date()).timeIntervalSince(started)))
    if s < 60 { return "\(s) s" }
    if s < 3600 { return "\(s / 60) min" }
    return "\(s / 3600) h \(s % 3600 / 60) min"
  }
}

/// One chat and the agents it started, oldest first.
struct Crew: Identifiable, Equatable {
  let id: String
  let title: String
  let updated: Date
  let working: Bool
  let agents: [Agent]
}

extension T3 {
  private static func openRecords() -> OpaquePointer? {
    let file = dir.appendingPathComponent("statev2.sqlite").path
    guard FileManager.default.fileExists(atPath: file) else { return nil }
    var db: OpaquePointer?
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
    sqlite3_busy_timeout(db, 300)
    return db
  }

  /// A few numbers that change whenever an agent starts, moves or ends. Read in well under a millisecond,
  /// so the page can ask often and read the rest only when this changed.
  static func crewStamp() -> String {
    guard let db = openRecords() else { return "" }
    defer { sqlite3_close(db) }
    let sql = """
    select (select count(*) || ' ' || coalesce(max(updated_at), '') from orchestration_v2_projection_subagents) || ' ' ||
      (select count(*) from orchestration_v2_projection_runs where status in ('running','starting','queued','preparing','waiting'))
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return "" }
    defer { sqlite3_finalize(st) }
    return sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_text(st, 0).map { String(cString: $0) } ?? "" : ""
  }

  /// The thirty chats touched last that started an agent. An agent's pull requests are the ones its own
  /// records name, or, when they name none, the links in its report.
  static func crews() -> [Crew] {
    guard let db = openRecords() else { return [] }
    defer { sqlite3_close(db) }
    let sql = """
    with chats as (
      select t.thread_id, t.title, t.updated_at,
        exists(select 1 from orchestration_v2_projection_runs r where r.thread_id = t.thread_id and r.status in ('running','starting','queued','preparing','waiting')) working
      from orchestration_v2_projection_threads t
      where t.deleted_at is null and json_extract(t.payload_json,'$.lineage.parentThreadId') is null
        and exists(select 1 from orchestration_v2_projection_subagents s where s.thread_id = t.thread_id)
      order by t.updated_at desc limit 30)
    select c.thread_id, c.title, c.updated_at, c.working, s.subagent_id, s.status, s.started_at, s.completed_at,
      json_extract(s.payload_json,'$.title'), json_extract(s.payload_json,'$.model'), json_extract(k.payload_json,'$.pullRequests'),
      case when json_type(k.payload_json,'$.pullRequests[0]') is null and s.payload_json like '%/pull/%' then json_extract(s.payload_json,'$.result') end
    from chats c join orchestration_v2_projection_subagents s on s.thread_id = c.thread_id
    left join orchestration_v2_projection_threads k on k.thread_id = s.child_thread_id
    order by c.updated_at desc, c.thread_id, s.started_at
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [] }
    defer { sqlite3_finalize(st) }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    var order: [String] = [], head: [String: (String, Date, Bool)] = [:], agents: [String: [Agent]] = [:]
    while sqlite3_step(st) == SQLITE_ROW {
      let chat = text(0)
      if head[chat] == nil { order.append(chat); head[chat] = (text(1), iso.date(from: text(2)) ?? .distantPast, sqlite3_column_int(st, 3) != 0) }
      var refs: [Agent.Ref] = []
      if let list = try? JSONSerialization.jsonObject(with: Data(text(10).utf8)) as? [[String: Any]] {
        for p in list { if let r = p["repository"] as? String, let n = p["number"] as? Int { refs.append(.init(repo: r, number: n)) } }
      }
      if refs.isEmpty { refs = links(in: text(11)) }
      let state: Agent.State = switch text(5) { case "completed": .done; case "failed": .failed; case "cancelled", "interrupted": .stopped; default: .working }
      let title = text(8).trimmingCharacters(in: .whitespacesAndNewlines)
      agents[chat, default: []].append(Agent(id: text(4), title: title.isEmpty ? "Agent" : title, model: modelName(text(9)), state: state,
                                             started: iso.date(from: text(6)) ?? .distantPast, ended: iso.date(from: text(7)), prs: refs))
    }
    return order.map { Crew(id: $0, title: head[$0]!.0.isEmpty ? "Chat" : head[$0]!.0, updated: head[$0]!.1, working: head[$0]!.2, agents: agents[$0] ?? []) }
  }

  /// The brief the chat handed this agent, and what the agent reported back.
  static func agentText(_ id: String) -> (brief: String, report: String) {
    guard let db = openRecords() else { return ("", "") }
    defer { sqlite3_close(db) }
    var st: OpaquePointer?
    let sql = "select json_extract(payload_json,'$.prompt'), json_extract(payload_json,'$.result') from orchestration_v2_projection_subagents where subagent_id = ?"
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return ("", "") }
    defer { sqlite3_finalize(st) }
    sqlite3_bind_text(st, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    guard sqlite3_step(st) == SQLITE_ROW else { return ("", "") }
    return (sqlite3_column_text(st, 0).map { String(cString: $0) } ?? "", sqlite3_column_text(st, 1).map { String(cString: $0) } ?? "")
  }

  /// The pull requests a text links to, each once, in the order they appear.
  static func links(in text: String) -> [Agent.Ref] {
    guard let re = try? NSRegularExpression(pattern: #"github\.com/([\w.-]+/[\w.-]+)/pull/(\d+)"#) else { return [] }
    var out: [Agent.Ref] = []
    let s = text as NSString
    for m in re.matches(in: text, range: NSRange(location: 0, length: s.length)) {
      let r = Agent.Ref(repo: s.substring(with: m.range(at: 1)), number: Int(s.substring(with: m.range(at: 2))) ?? 0)
      if !out.contains(r) { out.append(r) }
    }
    return out
  }

  /// "claude-opus-5-5" reads "Opus 5.5".
  static func modelName(_ raw: String) -> String {
    let p = raw.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
    guard let first = p.first else { return "" }
    return ([first.prefix(1).uppercased() + first.dropFirst()] + [p.dropFirst().joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
  }
}

/// What the Agents page shows. It reads only while the page is on screen.
@MainActor
final class Crews: ObservableObject {
  @Published var list: [Crew] = []
  @Published var chat: String?
  @Published var agent: String?
  @Published var texts: [String: (brief: [MDBlock], report: [MDBlock])] = [:]
  @Published var loaded = false
  /// In a small window: the chosen agent fills the page, and the chosen chat can be folded.
  @Published var reading1 = false
  @Published var shut = false
  private var stamp = ""
  private var timer: Timer?
  private var reading = false
  private var textState: [String: Agent.State] = [:]

  var crew: Crew? { list.first { $0.id == chat } }
  var picked: Agent? { crew?.agents.first { $0.id == agent } }

  func show() {
    load()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.load() } }
  }
  func hide() { timer?.invalidate(); timer = nil }

  func load() {
    if demo { if list.isEmpty { take(Crews.demoList) }; return }
    guard !reading else { return }
    reading = true
    let last = stamp
    Task.detached(priority: .userInitiated) {
      let now = T3.crewStamp()
      let fresh = now != last || now.isEmpty ? T3.crews() : nil
      await MainActor.run {
        self.reading = false
        self.stamp = now
        if let fresh { self.take(fresh) }
      }
    }
  }

  private func take(_ fresh: [Crew]) {
    loaded = true
    if list != fresh { list = fresh }
    if crew == nil { chat = list.first?.id; agent = nil }
    if picked == nil { agent = (crew?.agents.first { $0.state == .working } ?? crew?.agents.last)?.id }
    readText()
  }

  func pick(chat id: String) {
    guard chat != id else { return }
    chat = id
    agent = (crew?.agents.first { $0.state == .working } ?? crew?.agents.last)?.id
    readText()
  }
  func pick(agent id: String) { agent = id; readText() }
  /// A small window shows one chat's agents under it. The same chat again folds them away.
  func toggle(chat id: String) { if chat == id { shut.toggle() } else { shut = false; pick(chat: id) } }

  /// The brief never changes. The report arrives when the agent ends, so the text is read again then.
  private func readText() {
    guard let a = picked, textState[a.id] != a.state else { return }
    textState[a.id] = a.state
    let id = a.id
    if demo { let t = Crews.demoText(a); texts[id] = (Markdown.parse(t.0), Markdown.parse(t.1)); return }
    Task.detached(priority: .userInitiated) {
      let t = T3.agentText(id)
      let blocks = (Markdown.parse(t.brief), Markdown.parse(t.report))
      await MainActor.run { self.texts[id] = blocks }
    }
  }
}

// MARK: - The page

extension Crew {
  /// One color for a chat, the same every time: its card, its agents' line and the agent's own page share it.
  var tint: Color { Palette.colors[id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 7 }].color }
}

/// A small square with a symbol, the way the pull request cards mark what they are.
private struct Tile: View {
  let icon: String
  let tint: Color
  var size: CGFloat = 24
  var body: some View {
    Image(systemName: icon).font(.system(size: Zoom.s * size * 0.46, weight: .bold)).foregroundStyle(.white)
      .frame(width: z(size), height: z(size))
      .background(RoundedRectangle(cornerRadius: z(size * 0.3), style: .continuous).fill(tint.opacity(0.85)))
  }
}

struct AgentsPage: View {
  @ObservedObject var store: PRStore
  @ObservedObject var crews: Crews
  @ObservedObject var pages: Pages
  /// On the full screen desk the chosen agent shows at the side. In a small window it takes the page's place.
  var roomy = false

  var body: some View {
    Group {
      if crews.list.isEmpty {
        VStack(spacing: z(6)) {
          Text(crews.loaded ? "No chat has started an agent yet" : "").font(.system(size: Zoom.s * 15, weight: .semibold))
          if crews.loaded { Text("When a chat in T3 Code hands work to agents, they show here.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if !roomy, crews.reading1, let a = crews.picked, let c = crews.crew {
        VStack(alignment: .leading, spacing: 0) {
          Button { crews.reading1 = false } label: {
            HStack(spacing: z(4)) { Image(systemName: "chevron.left").font(.system(size: Zoom.s * 11, weight: .semibold)); Text("Agents") }
              .font(.system(size: Zoom.s * 12.5, weight: .medium)).foregroundStyle(.secondary).contentShape(Rectangle())
          }
          .buttonStyle(.plain).padding(.horizontal, z(14)).padding(.bottom, z(8))
          AgentPane(agent: a, crew: c, store: store, pages: pages, text: crews.texts[a.id], side: z(10)).id(a.id)
        }
      } else {
        ScrollView(showsIndicators: true) {
          LazyVStack(spacing: z(8)) {
            legend
            ForEach(crews.list) { c in
              CrewCard(crew: c, open: c.id == crews.chat && !crews.shut, picked: roomy && store.opened == nil ? crews.agent : nil, store: store,
                       toggle: { crews.toggle(chat: c.id) },
                       pick: { crews.pick(chat: c.id); crews.shut = false; crews.pick(agent: $0); crews.reading1 = true; store.opened = nil })
            }
          }
          .padding(.horizontal, z(8)).padding(.bottom, z(14))
        }
        .background(QuietScroller())
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onAppear { crews.show() }
    .onDisappear { crews.hide() }
  }

  /// One quiet line that says what the page shows, in the page's own shapes.
  private var legend: some View {
    HStack(spacing: z(7)) {
      Tile(icon: "bubble.left.fill", tint: .gray, size: 16)
      Text("A chat")
      Image(systemName: "arrow.right").font(.system(size: Zoom.s * 9, weight: .bold)).foregroundStyle(.tertiary)
      Node(state: .done, size: 14)
      Text("the agents it started")
      Image(systemName: "arrow.right").font(.system(size: Zoom.s * 9, weight: .bold)).foregroundStyle(.tertiary)
      Text("#12").font(.system(size: Zoom.s * 10.5, weight: .semibold, design: .rounded)).padding(.horizontal, z(6)).frame(height: z(16)).background(Capsule().fill(Color.primary.opacity(0.12)))
      Text("their pull requests")
      Spacer(minLength: 0)
    }
    .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
    .padding(.horizontal, z(8)).padding(.bottom, z(2))
  }
}

/// The round mark of an agent: green when done, amber while it works, red when it failed.
private struct Node: View {
  let state: Agent.State
  var size: CGFloat = 18
  var body: some View {
    Image(systemName: state.icon).font(.system(size: Zoom.s * size * 0.5, weight: .heavy)).foregroundStyle(.white)
      .frame(width: z(size), height: z(size)).background(Circle().fill(state.color))
  }
}

extension Agent.State {
  var icon: String { switch self { case .working: "ellipsis"; case .done: "checkmark"; case .failed: "xmark"; case .stopped: "minus" } }
  var color: Color { switch self { case .working: Status.waiting.color; case .done: Status.approved.color; case .failed: Status.blocked.color; case .stopped: Color.gray.opacity(0.7) } }
  var word: String { switch self { case .working: "Working"; case .done: "Done"; case .failed: "Failed"; case .stopped: "Stopped" } }
}

/// One chat as a card: its name on top, and its agents under it on one line that starts at the chat.
private struct CrewCard: View {
  let crew: Crew
  let open: Bool
  let picked: String?
  let store: PRStore
  let toggle: () -> Void
  let pick: (String) -> Void

  var body: some View {
    let busy = crew.agents.filter { $0.state == .working }.count
    Card(tint: crew.tint) {
      Button(action: toggle) {
        HStack(spacing: z(8)) {
          Tile(icon: "bubble.left.fill", tint: crew.tint)
          VStack(alignment: .leading, spacing: z(1)) {
            Text(crew.title).font(.system(size: Zoom.s * 14.5, weight: .bold, design: .rounded)).lineLimit(1)
            Text(busy > 0 ? "\(busy) working now" : "Chat · \(ago(crew.updated)) ago".replacingOccurrences(of: "now ago", with: "just now"))
              .font(.system(size: Zoom.s * 11)).foregroundStyle(busy > 0 ? AnyShapeStyle(Status.waiting.color) : AnyShapeStyle(.secondary))
          }
          Spacer(minLength: z(6))
          // Folded, the card still says how its agents did: one dot each.
          if !open {
            HStack(spacing: z(3)) {
              ForEach(crew.agents.suffix(10)) { Circle().fill($0.state.color).frame(width: z(6), height: z(6)) }
            }
          }
          Text("\(crew.agents.count) agent\(crew.agents.count == 1 ? "" : "s")").font(.system(size: Zoom.s * 11, weight: .semibold))
            .padding(.horizontal, z(8)).frame(height: z(20)).background(Capsule().fill(crew.tint.opacity(0.22)))
          Image(systemName: "chevron.down").font(.system(size: Zoom.s * 9, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 0 : -90))
        }
        .padding(.horizontal, z(8)).padding(.vertical, z(7)).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ForEach(Array(crew.agents.enumerated()), id: \.element.id) { i, a in
          AgentRow(agent: a, tint: crew.tint, last: i == crew.agents.count - 1, store: store, on: a.id == picked) { pick(a.id) }
        }
      }
    }
  }
}

private struct AgentRow: View {
  let agent: Agent
  let tint: Color
  let last: Bool
  let store: PRStore
  let on: Bool
  let pick: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: pick) {
      HStack(alignment: .center, spacing: z(10)) {
        // The line comes down from the chat and ends at the last agent.
        ZStack(alignment: .top) {
          VStack(spacing: 0) {
            Rectangle().fill(tint.opacity(0.45)).frame(width: z(2))
            Rectangle().fill(last ? Color.clear : tint.opacity(0.45)).frame(width: z(2))
          }
          Node(state: agent.state).frame(maxHeight: .infinity)
        }
        .frame(width: z(24))
        VStack(alignment: .leading, spacing: z(2)) {
          Text(agent.title).font(.system(size: Zoom.s * 13, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
          Text(([agent.state == .working ? "Working" : nil, agent.model, agent.took] as [String?]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary)
        }
        .padding(.vertical, z(8))
        Spacer(minLength: z(4))
        HStack(spacing: z(4)) { ForEach(agent.prs.prefix(2), id: \.self) { PRChip(ref: $0, pr: store.known($0)) } }
      }
      .padding(.horizontal, z(8))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(on ? tint.opacity(0.38) : Color.primary.opacity(h.v ? 0.07 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { Hover.set(h, $0) }
  }
}

/// A pull request's number, with the color of where it stands when Perch knows it.
private struct PRChip: View {
  let ref: Agent.Ref
  let pr: PR?
  var body: some View {
    HStack(spacing: z(4)) {
      if let pr { Circle().fill(pr.dot).frame(width: z(6), height: z(6)) }
      Text("#\(String(ref.number))").font(.system(size: Zoom.s * 11, weight: .semibold, design: .rounded).monospacedDigit())
    }
    .padding(.horizontal, z(7)).frame(height: z(20)).background(Capsule().fill(Color.primary.opacity(0.12)))
  }
}

extension PRStore {
  /// The pull request as Perch holds it, when it is one Perch watches and it is still open.
  func known(_ r: Agent.Ref) -> PR? {
    guard let repo = Repos.all.first(where: { $0.lowercased() == r.repo.lowercased() }) else { return nil }
    return find(Repos.id(repo, r.number))
  }
}

/// One agent in full: where it stands, its pull requests and what happened to them, its brief and its report.
struct AgentPane: View {
  let agent: Agent
  let crew: Crew
  @ObservedObject var store: PRStore
  @ObservedObject var pages: Pages
  let text: (brief: [MDBlock], report: [MDBlock])?
  var side: CGFloat = z(10)

  var body: some View {
    ScrollView(showsIndicators: true) {
      VStack(alignment: .leading, spacing: z(8)) {
        Card(tint: crew.tint) {
          VStack(alignment: .leading, spacing: z(9)) {
            HStack(spacing: z(7)) {
              HStack(spacing: z(5)) {
                Image(systemName: agent.state.icon).font(.system(size: Zoom.s * 9, weight: .heavy))
                Text(agent.state.word).font(.system(size: Zoom.s * 11.5, weight: .bold))
              }
              .foregroundStyle(.white).padding(.horizontal, z(9)).frame(height: z(22)).background(Capsule().fill(agent.state.color))
              Tile(icon: "bubble.left.fill", tint: crew.tint, size: 18)
              Text(crew.title).font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
              Spacer(minLength: z(8))
              Button { T3.open(Chat(id: crew.id, title: crew.title, updated: crew.updated, working: crew.working, archived: false)) } label: {
                Text("Open the chat").font(.system(size: Zoom.s * 11.5, weight: .semibold)).padding(.horizontal, z(10)).frame(height: z(24))
                  .glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
              }
              .buttonStyle(.plain)
            }
            Text(agent.title).font(.system(size: Zoom.s * 20, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: z(14)) {
              fact("cpu", agent.model)
              fact("clock", (agent.state == .working ? "Working for " : "Took ") + agent.took)
              fact("calendar", "Started " + agoWords(agent.started))
            }
          }
          .padding(z(12)).frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(agent.prs, id: \.self) { r in PRStory(ref: r, store: store, detail: store.known(r).flatMap { pages.details[$0.id] }) }
        if let text {
          Fold(icon: "text.alignleft", tint: crew.tint, title: "Brief", note: "What the chat told this agent", blocks: text.brief)
          if !text.report.isEmpty { Fold(icon: "checkmark.bubble.fill", tint: agent.state.color, title: "Report", note: "What the agent said when it ended", blocks: text.report) }
        }
      }
      .padding(.horizontal, side).padding(.bottom, z(14))
      .frame(maxWidth: z(900), alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(QuietScroller())
  }

  @ViewBuilder private func fact(_ icon: String, _ text: String) -> some View {
    if !text.isEmpty {
      HStack(spacing: z(5)) { Image(systemName: icon).font(.system(size: Zoom.s * 10.5, weight: .semibold)); Text(text) }
        .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
    }
  }
}

/// The top line of a part of the agent's page: a mark, a name, and a few words on what it is.
private struct PartHead<Trailing: View>: View {
  let icon: String
  let tint: Color
  let title: String
  let note: String
  @ViewBuilder var trailing: Trailing
  var body: some View {
    HStack(spacing: z(8)) {
      Tile(icon: icon, tint: tint, size: 22)
      Text(title).font(.system(size: Zoom.s * 14, weight: .bold, design: .rounded))
      Text(note).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).lineLimit(1)
      Spacer(minLength: z(8))
      trailing
    }
    .padding(.horizontal, z(8)).padding(.top, z(7)).padding(.bottom, z(5))
  }
}

/// A long text behind a title. Short until asked for all of it.
private struct Fold: View {
  let icon: String
  let tint: Color
  let title: String
  let note: String
  let blocks: [MDBlock]
  @StateObject private var open = Box(false)

  var body: some View {
    let long = blocks.count > 8
    Card {
      PartHead(icon: icon, tint: tint, title: title, note: note) {
        if long { Button(open.v ? "Show less" : "Show all") { open.v.toggle() }.buttonStyle(.plain).font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(Color.accentColor) }
      }
      MarkdownView(blocks: long && !open.v ? Array(blocks.prefix(8)) : blocks)
        .padding(.horizontal, z(10)).padding(.top, z(4)).padding(.bottom, z(10)).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// One pull request of the agent: where it stands now, and every step since it opened, oldest first.
private struct PRStory: View {
  let ref: Agent.Ref
  @ObservedObject var store: PRStore
  let detail: PRDetail?

  private struct Step: Identifiable { let id: String; let at: Date; let color: Color; let icon: String; let text: String; var note = "" }

  var body: some View {
    let pr = store.known(ref)
    Card(tint: pr?.status.color) {
      PartHead(icon: "arrow.triangle.branch", tint: pr?.status.color ?? .gray, title: "Pull request #\(String(ref.number))",
               note: pr?.status.label ?? "Closed, merged, or not in a repository Perch watches") {
        Button(pr == nil ? "Open on GitHub" : "Open") {
          if let pr { store.open(pr.id) } else { openLink("https://github.com/\(ref.repo)/pull/\(ref.number)") }
        }
        .buttonStyle(.plain).font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(Color.accentColor)
      }
      if let pr {
        VStack(alignment: .leading, spacing: 0) {
          let all = steps(pr)
          ForEach(Array(all.enumerated()), id: \.element.id) { i, s in
            HStack(alignment: .top, spacing: z(10)) {
              VStack(spacing: 0) {
                Image(systemName: s.icon).font(.system(size: Zoom.s * 8, weight: .heavy)).foregroundStyle(.white)
                  .frame(width: z(18), height: z(18)).background(Circle().fill(s.color))
                if i < all.count - 1 { Rectangle().fill(Color.primary.opacity(0.14)).frame(width: z(2)).frame(maxHeight: .infinity) }
              }
              VStack(alignment: .leading, spacing: z(2)) {
                Text(s.text).font(.system(size: Zoom.s * 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if !s.note.isEmpty { Text(s.note).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
              }
              .padding(.top, z(1)).padding(.bottom, z(12))
              Spacer(minLength: z(8))
              Text(agoWords(s.at)).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).padding(.top, z(2))
            }
          }
        }
        .padding(.horizontal, z(10)).padding(.top, z(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { store.warm(pr.id, stamp: pr.stamp) }
      }
    }
  }

  /// Commits before the first review are the work. Commits after one are fixes.
  private func steps(_ pr: PR) -> [Step] {
    var out: [Step] = []
    let quiet = Color.gray.opacity(0.7)
    let firstReview = pr.rounds.first?.at
    if let d = detail {
      out.append(Step(id: "open", at: d.createdAt, color: quiet, icon: "plus", text: "Opened"))
      for c in d.commits {
        guard firstReview.map({ c.at > $0 }) ?? false else { continue }
        out.append(Step(id: "c" + c.id, at: c.at, color: Color.accentColor, icon: "hammer.fill", text: "Fix pushed", note: c.message.split(separator: "\n").first.map(String.init) ?? ""))
      }
    }
    for r in pr.rounds {
      let word = switch r.status { case .approved: "Approved"; case .waiting: "Reviewed: only the reviewer's yes is missing"; case .blocked: "Reviewed: not ready"; default: "Reviewed" }
      // Older reviews keep no note. The newest one's note is on the pull request itself.
      out.append(Step(id: "r" + r.key, at: r.at, color: r.status.color, icon: r.status == .approved ? "checkmark" : "eye.fill", text: word, note: r.note.isEmpty && r.key == pr.rounds.last?.key ? pr.note : r.note))
      if let t = store.relayed["\(pr.id)|\(r.key)"] { out.append(Step(id: "s" + r.key, at: t, color: quiet, icon: "bubble.left.fill", text: "Review sent back")) }
    }
    if let t = pr.sentAt { out.append(Step(id: "slack", at: t, color: quiet, icon: "paperplane.fill", text: "Sent to Slack for review")) }
    return out.sorted { $0.at < $1.at }
  }
}
