// The task board as it is drawn: one line to write a task, the tasks under three plain names, and a page for
// the one you pick. A row is a mark, a title and a time. A page is a title, one line and one button.
import AppKit
import SwiftUI

/// The mark at the start of a task's row: where it stands, as one small shape.
struct PhaseMark: View {
  let phase: Phase
  var why = ""
  @StateObject private var pulse = Box(false)

  private var icon: String {
    if phase == .needs { return why.contains("asks") || why.contains("waits") ? "questionmark" : why.contains("Approved") ? "checkmark" : why.contains("finished") ? "ellipsis" : "exclamationmark" }
    return phase.icon
  }

  var body: some View {
    ZStack {
      switch phase {
      case .inbox, .queued:
        Circle().strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: z(1.5), dash: [z(2.5), z(2.5)])).frame(width: z(13), height: z(13))
      case .planned:
        Circle().strokeBorder(Color.accentColor, lineWidth: z(1.5)).frame(width: z(13), height: z(13))
      case .working:
        // A ring that leaves the dot, slowly: an agent is at it.
        Circle().strokeBorder(phase.color, lineWidth: z(1.5)).frame(width: z(9), height: z(9)).scaleEffect(pulse.v ? 2.2 : 1).opacity(pulse.v ? 0 : 0.7)
          .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse.v)
          .onAppear { pulse.v = true }
        Circle().fill(phase.color).frame(width: z(9), height: z(9))
      default:
        Circle().fill(phase == .needs && why.contains("Approved") ? Status.approved.color : phase.color).frame(width: z(18), height: z(18))
        Image(systemName: icon).font(.system(size: Zoom.s * 8.5, weight: .heavy)).foregroundStyle(.white)
      }
    }
    .frame(width: z(20))
    .help(why.isEmpty ? phase.label : why)
  }
}

/// A small quiet button with words, the kind a row shows under the pointer.
struct QuietPill: View {
  let title: String
  var tint: Color? = nil
  let help: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(tint == nil ? Color.primary : Color.white)
        .padding(.horizontal, z(11)).frame(height: z(24))
        .glass(Capsule(), tint: tint, plain: Color.primary.opacity(0.09))
        .contentShape(Capsule())
    }
    .buttonStyle(Press()).help(help)
  }
}

/// Where a new task is written: one line, and Return.
struct NewTask: View {
  @ObservedObject var board: Board
  let nav: Nav
  var small = false
  @StateObject private var text = Box("")
  @FocusState private var focused: Bool

  var body: some View {
    HStack(alignment: .center, spacing: z(10)) {
      Image(systemName: "plus").font(.system(size: Zoom.s * 13, weight: .bold)).foregroundStyle(focused ? Color.accentColor : Color.secondary)
        .frame(width: z(20))
      TextField("What do you want done?", text: $text.v, axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: Zoom.s * 15)).lineLimit(1...5).focused($focused)
        .onSubmit(add)
      if board.places.count > 1, let p = board.place { PlaceMenu(board: board, current: p) { board.choose($0) } }
    }
    .padding(.horizontal, z(14)).padding(.vertical, z(14))
    .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
    .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(focused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.07), lineWidth: 1))
    .animation(.easeOut(duration: 0.12), value: focused)
    .contentShape(Rectangle())
    .onTapGesture { focused = true }
  }

  private func add() {
    guard board.add(text.v, place: board.place) != nil else { return }
    // It lands on the list, its plan on the way. You stay where you are, free to write the next one.
    withAnimation(.snappy(duration: 0.25)) { text.v = "" }
  }
}

/// Picks the project a task belongs to.
struct PlaceMenu: View {
  @ObservedObject var board: Board
  let current: Place
  var plain = false
  let pick: (Place) -> Void

  var body: some View {
    Menu {
      ForEach(board.places) { p in
        Button { pick(p) } label: { if p.id == current.id { Label(p.title, systemImage: "checkmark") } else { Text(p.title) } }
      }
    } label: {
      Chip(icon: "folder", text: current.title, arrow: true, plain: plain)
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("The project in T3 Code this task belongs to")
  }
}

/// A small label with an icon: a project, a model.
struct Chip: View {
  var icon: String? = nil
  let text: String
  var arrow = false
  var plain = false

  var body: some View {
    HStack(spacing: z(4)) {
      if let icon { Image(systemName: icon).font(.system(size: Zoom.s * 9.5, weight: .semibold)) }
      Text(text).font(.system(size: Zoom.s * 11.5, weight: .medium)).lineLimit(1)
      if arrow { Image(systemName: "chevron.down").font(.system(size: Zoom.s * 7.5, weight: .bold)).opacity(0.7) }
    }
    .foregroundStyle(.secondary)
    .padding(.horizontal, plain ? 0 : z(9)).frame(height: z(24))
    .background { if !plain { Capsule().fill(Color.primary.opacity(0.07)) } }
  }
}

// MARK: - The list

struct TaskRow: View {
  let job: Todo
  let drafting: Bool
  let sending: Bool
  var quick = false
  let minute: Int
  let board: Board
  let store: PRStore
  let pick: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    HStack(spacing: z(11)) {
      PhaseMark(phase: sending ? .working : job.phase, why: sending ? "Starting an agent" : drafting ? "Writing a plan" : job.why)
      Text(job.title).font(.system(size: Zoom.s * (quick ? 13 : 14), weight: .medium)).lineLimit(1)
        .foregroundStyle(job.phase == .done ? Color.secondary : Color.primary)
      Spacer(minLength: z(8))
      if h.v { action }
      else { Text(ago(job.moved)).font(.system(size: Zoom.s * 11, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary) }
    }
    .padding(.horizontal, z(10)).frame(height: z(quick ? 42 : 46))
    .background(RoundedRectangle(cornerRadius: z(8)).fill(Color.primary.opacity(h.v ? 0.07 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0, row: true) }
    .onTapGesture(perform: pick)
    .contextMenu {
      Button("Open") { pick() }
      if job.thread != nil, !board.ownRun(job) { Button("Open the chat in T3 Code") { board.openChat(job) } }
      if let u = job.prURL { Button("Open the pull request on GitHub") { openLink(u) } }
      if job.thread == nil { Button("Send to an agent") { board.send(job.id) } }
      Divider()
      Button("Remove from the board") { board.remove(job.id) }
    }
  }

  /// The one thing to do with it now.
  @ViewBuilder private var action: some View {
    let pr = job.pr.flatMap { store.find($0) }
    switch job.phase {
    case .planned:
      QuietPill(title: "Send", tint: .accentColor, help: "Send the plan to an agent") { board.send(job.id) }
    case .needs:
      if let pr, pr.canMerge || store.merging[pr.id] != nil {
        let look = MergeLook.of(store.merging[pr.id], oneWay: store.proof(pr.id)?.oneWay != nil)
        QuietPill(title: look.short, tint: look.color, help: look.help) { store.merge(pr) }.disabled(look.busy)
      }
      else if let pr { QuietPill(title: "Open", help: "Open its pull request") { store.open(pr.id) } }
      else if job.thread != nil, !board.ownRun(job) { QuietPill(title: "Answer", tint: job.phase.color, help: "Open the chat in T3 Code") { board.openChat(job) } }
    case .review:
      if let pr { QuietPill(title: "Read", help: "Open its pull request") { store.open(pr.id, tab: .files) } }
      else if let u = job.prURL { QuietPill(title: "Open", help: "Open the pull request on GitHub") { openLink(u) } }
    case .working:
      if job.thread != nil, !board.ownRun(job) { QuietPill(title: "Watch", help: "Open the chat in T3 Code") { board.openChat(job) } }
    default: EmptyView()
    }
  }
}

/// The board: the line to write a task, then the tasks under three plain names.
struct TaskList: View {
  @ObservedObject var board: Board
  @ObservedObject var nav: Nav
  let store: PRStore
  var fits = false
  @StateObject private var allDone = Box(false)
  /// What waits on you, what is on its way, and what is behind you.
  private static let groups: [(name: String, phases: [Phase])] = [("Needs you", [.needs, .planned]), ("Waiting", [.working, .review, .queued, .inbox]), ("Done", [.done])]

  var body: some View {
    VStack(spacing: 0) {
      NewTask(board: board, nav: nav, small: fits).padding(.horizontal, z(10)).padding(.bottom, z(20))
      ScrollView(showsIndicators: true) {
        VStack(alignment: .leading, spacing: z(18)) {
          ForEach(TaskList.groups, id: \.name) { g in
            let jobs = g.phases.flatMap { p in board.all.filter { $0.phase == p } }
            if !jobs.isEmpty { section(g.name, jobs, done: g.name == "Done") }
          }
          if board.all.isEmpty {
            Text(board.canRun ? "Write one line. An agent does it." : "Tasks need a coding agent on this Mac: Claude Code, Codex or Gemini.")
              .font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.vertical, z(40))
          }
        }
        .padding(.horizontal, z(10)).padding(.bottom, z(8))
        .background(QuietScroller())
      }
    }
  }

  private func section(_ name: String, _ jobs: [Todo], done: Bool) -> some View {
    // Finished work is history: it waits behind a word.
    let shown = done && !allDone.v ? [] : jobs
    return VStack(alignment: .leading, spacing: z(2)) {
      HStack(spacing: z(6)) {
        Text(name).font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(.secondary)
        if done { Text("\(jobs.count)").font(.system(size: Zoom.s * 11.5, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary) }
        Spacer()
        if done {
          Button(allDone.v ? "Hide" : "Show") { Feel.play(.step); withAnimation(.snappy(duration: 0.22)) { allDone.v.toggle() } }
            .buttonStyle(.plain).font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, z(10)).padding(.bottom, z(4))
      ForEach(shown) { j in
        TaskRow(job: j, drafting: board.drafting.contains(j.id), sending: board.sending.contains(j.id),
                quick: fits, minute: Int(Date().timeIntervalSince1970 / 60), board: board, store: store) { pick(j) }
          .transition(.opacity.combined(with: .offset(y: z(-4))))
      }
    }
    .animation(.snappy(duration: 0.25), value: jobs.map(\.id))
  }

  private func pick(_ j: Todo) {
    Feel.play(.tap)
    nav.memory = false; nav.opened = nil; nav.clash = nil
    nav.task = j.id
    if fits { nav.side = .tasks; NotificationCenter.default.post(name: .openApp, object: nil) }
  }
}

// MARK: - One task

/// The bar over an open task: the way back, and the few things beside the page's one button.
struct TaskBar: View {
  @ObservedObject var board: Board
  @ObservedObject var nav: Nav

  var body: some View {
    let job = nav.memory ? nil : board.find(nav.task)
    HStack(spacing: z(8)) {
      Button { nav.task = nil; nav.memory = false } label: {
        HStack(spacing: z(4)) {
          Image(systemName: "chevron.left").font(.system(size: Zoom.s * 11, weight: .bold))
          Text("Tasks").font(.system(size: Zoom.s * 12, weight: .semibold))
        }
        .padding(.horizontal, z(10)).frame(height: z(26)).glass(Capsule(), plain: Color.primary.opacity(0.1)).contentShape(Capsule())
      }
      .buttonStyle(.plain).help("Back to the list (Esc)")
      Spacer()
      if let job {
        if job.thread != nil, !board.ownRun(job) { tool("bubble.left.fill", "Open the chat in T3 Code") { board.openChat(job) } }
        if let u = job.prURL { tool("safari", "Open the pull request on GitHub") { openLink(u) } }
        tool("trash", "Remove from the board. The chat and the pull request stay") { board.remove(job.id) }
      }
    }
  }

  private func tool(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: Zoom.s * 11, weight: .semibold))
        .frame(width: z(26), height: z(26)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
    }
    .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
  }
}

struct TaskPage: View {
  @ObservedObject var board: Board
  @ObservedObject var nav: Nav
  @ObservedObject var store: PRStore
  let id: String
  @StateObject private var word = Box("")
  @StateObject private var telling = Box(false)
  @StateObject private var planOpen = Box(CommandLine.arguments.contains("--planopen"))

  var body: some View {
    if let j = board.find(id) {
      ScrollView(showsIndicators: true) {
        VStack(alignment: .leading, spacing: z(16)) {
          title(j)
          state(j)
          HStack(spacing: z(10)) { next(j); if j.thread == nil { where_(j) }; Spacer(minLength: 0) }.padding(.top, z(2))
          if let r = board.agentRun(of: j) { TaskRunCard(run: r) }
          if j.thread != nil, j.phase != .done { tell }
          if let n = j.number { pull(j, n) }
          plan(j).padding(.top, z(6))
        }
        .padding(.horizontal, z(28)).padding(.top, z(14)).padding(.bottom, z(28))
        .frame(maxWidth: z(720), alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(QuietScroller())
      }
    }
  }

  @ViewBuilder private func title(_ j: Todo) -> some View {
    if j.thread != nil {
      Text(j.title).font(.system(size: Zoom.s * 26, weight: .bold, design: .rounded)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    } else {
      TextField("Name it", text: Binding(get: { board.find(id)?.title ?? "" }, set: { board.edit(id, title: $0) }), axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: Zoom.s * 26, weight: .bold, design: .rounded)).lineLimit(1...3)
    }
  }

  /// One line: where it stands.
  private func state(_ j: Todo) -> some View {
    let drafting = board.drafting.contains(id), sending = board.sending.contains(id)
    let words = sending ? "Starting an agent" : drafting ? "Writing a plan" : !j.why.isEmpty ? j.why
      : j.phase == .inbox ? "No plan yet" : j.phase == .planned ? "Plan ready" : j.phase.label
    return HStack(spacing: z(8)) {
      if drafting || sending || j.phase == .working { ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: z(9), height: z(9)) }
      else { Circle().fill(j.phase == .planned ? Color.accentColor : j.phase.color).frame(width: z(9), height: z(9)) }
      Text(words).font(.system(size: Zoom.s * 14, weight: .medium)).foregroundStyle(.secondary)
    }
  }

  /// The one next step, big.
  @ViewBuilder private func next(_ j: Todo) -> some View {
    let pr = j.pr.flatMap { store.find($0) }
    if j.thread == nil {
      if j.phase == .queued { BigButton(title: "Next in line", icon: "hourglass", color: nil) {}.disabled(true) }
      else {
        BigButton(title: board.sending.contains(id) ? "Starting" : "Send to an agent", icon: "paperplane.fill", busy: board.sending.contains(id), key: .return) { board.send(id) }
          .disabled(board.drafting.contains(id) || !board.canRun).opacity(board.canRun ? 1 : 0.5)
          .help(board.canRun ? "Starts the agent in a worktree and a branch of its own (Command Return)" : "This needs a coding agent on this Mac: Claude Code, Codex or Gemini")
      }
    } else if let pr, store.merged.contains(pr.id) { MergedPill() }
    else if let pr, pr.canMerge || store.merging[pr.id] != nil {
      let look = MergeLook.of(store.merging[pr.id], oneWay: store.proof(pr.id)?.oneWay != nil)
      BigButton(title: look.title, icon: look.icon, color: look.color, busy: look.busy) { store.merge(pr) }.help(look.help)
    } else if j.phase == .needs, j.number == nil, board.ownRun(j), board.agentRun(of: j)?.busy != true {
      BigButton(title: "Pick it up again", icon: "arrow.clockwise", color: j.phase.color) { Task { _ = await board.tell(id, "Go on with the task. If you are done, open the pull request.") } }
    } else if j.phase == .needs, j.number == nil, !board.ownRun(j) {
      BigButton(title: "Open the chat", icon: "bubble.left.fill", color: j.phase.color) { board.openChat(j) }
    } else if let pr, j.phase != .done {
      BigButton(title: "Read the pull request", icon: "eye.fill", color: j.phase == .needs ? j.phase.color : nil) { store.open(pr.id, tab: .files) }
    } else if j.phase == .working, !board.ownRun(j) {
      BigButton(title: "Watch", icon: "bubble.left.fill", color: nil) { board.openChat(j) }
    } else if let u = j.prURL, j.phase != .done {
      BigButton(title: "Open the pull request", icon: "arrow.up.right", color: nil) { openLink(u) }
    }
  }

  /// Before it goes: where, and on what. Two quiet choices beside the button.
  @ViewBuilder private func where_(_ j: Todo) -> some View {
    if let p = board.places.first(where: { $0.id == j.place }), board.places.count > 1 { PlaceMenu(board: board, current: p) { board.set(id, place: $0) } }
    if let e = j.engine ?? board.engine, board.engines.count > 1 {
      Menu {
        ForEach(board.engines, id: \.self) { m in
          Button { board.set(id, engine: m) } label: { if m.model == e.model && m.provider == e.provider { Label(m.name, systemImage: "checkmark") } else { Text(m.name) } }
        }
      } label: { Chip(icon: "cpu", text: e.name, arrow: true) }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Who runs it: an agent on this Mac, or a model your T3 Code chats used lately")
    }
  }

  private func pull(_ j: Todo, _ n: Int) -> some View {
    let pr = j.pr.flatMap { store.find($0) }
    return TapRow(action: { if let pr { store.open(pr.id) } else if let u = j.prURL { openLink(u) } }) {
      Image(systemName: "arrow.triangle.pull").font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.secondary).frame(width: z(20))
      Text(pr?.title ?? j.prTitle ?? j.title).font(.system(size: Zoom.s * 14, weight: .medium)).lineLimit(1)
      Text("#\(String(n))").font(.system(size: Zoom.s * 12, weight: .medium).monospacedDigit()).foregroundStyle(.tertiary)
      Spacer()
      Image(systemName: pr == nil ? "arrow.up.right" : "chevron.right").font(.system(size: Zoom.s * 9, weight: .bold)).foregroundStyle(.tertiary)
    }
    .padding(.horizontal, z(-8))
  }

  /// One line to the agent, without leaving the page.
  private var tell: some View {
    let words = word.v.trimmingCharacters(in: .whitespacesAndNewlines)
    return HStack(spacing: z(8)) {
      TextField("Tell the agent something", text: $word.v, axis: .vertical).textFieldStyle(.plain).font(.system(size: Zoom.s * 14)).lineLimit(1...6)
        .onSubmit(say)
      if !words.isEmpty {
        Button(action: say) {
          Image(systemName: telling.v ? "ellipsis" : "arrow.up").font(.system(size: Zoom.s * 11, weight: .heavy)).foregroundStyle(.white)
            .frame(width: z(24), height: z(24)).background(Circle().fill(Color.accentColor))
        }
        .buttonStyle(Press()).disabled(telling.v).help("It lands as the agent's next turn")
      }
    }
    .padding(.horizontal, z(14)).padding(.vertical, z(12))
    .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
    .overlay(RoundedRectangle(cornerRadius: z(14), style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
  }

  private func say() {
    let words = word.v.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty, !telling.v else { return }
    telling.v = true
    Task { if await board.tell(id, words) { word.v = ""; store.flash("Sent to the agent") }; telling.v = false }
  }

  /// The plan, folded: there to read or change, and out of the way otherwise.
  private func plan(_ j: Todo) -> some View {
    let drafting = board.drafting.contains(id), sent = j.thread != nil
    return VStack(alignment: .leading, spacing: z(12)) {
      Button { Feel.play(.step); withAnimation(.snappy(duration: 0.22)) { planOpen.v.toggle() } } label: {
        HStack(spacing: z(5)) {
          Image(systemName: "chevron.right").font(.system(size: Zoom.s * 8.5, weight: .bold)).rotationEffect(.degrees(planOpen.v ? 90 : 0))
          Text("Plan").font(.system(size: Zoom.s * 12.5, weight: .medium))
        }
        .foregroundStyle(.secondary).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if planOpen.v {
        VStack(alignment: .leading, spacing: z(12)) {
          if sent {
            PlanText(text: j.plan.isEmpty ? j.want : j.plan)
          } else if drafting, j.plan.isEmpty {
            Writing()
          } else {
            editor(Binding(get: { board.find(id)?.plan ?? "" }, set: { board.edit(id, plan: $0) }), min: 120, hint: "The steps, when it is done, and what to leave alone")
            if board.hasAI {
              Button(j.plan.isEmpty ? "Write it for me" : "Write it again") { board.edit(id, plan: ""); board.draft(id) }
                .buttonStyle(.plain).font(.system(size: Zoom.s * 12.5, weight: .medium)).foregroundStyle(Color.accentColor)
            }
          }
          Text("You asked").font(.system(size: Zoom.s * 12, weight: .medium)).foregroundStyle(.tertiary).padding(.top, z(4))
          Text(j.want).font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .transition(.opacity)
      }
    }
  }

  private func editor(_ text: Binding<String>, min: CGFloat, hint: String) -> some View {
    TextEditor(text: text).font(.system(size: Zoom.s * 13)).lineSpacing(z(3)).scrollContentBackground(.hidden).scrollDisabled(true)
      .frame(minHeight: z(min)).fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, z(9)).padding(.vertical, z(11))
      .overlay(alignment: .topLeading) {
        if text.wrappedValue.isEmpty { Text(hint).font(.system(size: Zoom.s * 13)).foregroundStyle(.tertiary).padding(.horizontal, z(14)).padding(.vertical, z(11)).allowsHitTesting(false) }
      }
      .background(RoundedRectangle(cornerRadius: z(14), style: .continuous).fill(Tone.card))
  }
}

/// A plan that went out, drawn to be read: its three headings stand out, its steps are a list.
struct PlanText: View {
  let text: String
  private static let heads: Set<String> = ["What to do", "Done when", "Leave alone"]

  var body: some View {
    VStack(alignment: .leading, spacing: z(5)) {
      ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
        let l = raw.trimmingCharacters(in: .whitespaces)
        if PlanText.heads.contains(l) {
          Text(l).font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.secondary).padding(.top, z(4))
        } else if l.hasPrefix("- ") {
          HStack(alignment: .firstTextBaseline, spacing: z(8)) {
            Circle().fill(Color.secondary.opacity(0.6)).frame(width: z(4), height: z(4)).offset(y: z(-3))
            Text(String(l.dropFirst(2))).font(.system(size: Zoom.s * 13)).fixedSize(horizontal: false, vertical: true)
          }
        } else if !l.isEmpty {
          Text(l).font(.system(size: Zoom.s * 13)).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .textSelection(.enabled)
  }
}

/// Grey lines that breathe while the plan is being written.
private struct Writing: View {
  @StateObject private var on = Box(false)
  var body: some View {
    VStack(alignment: .leading, spacing: z(10)) {
      ForEach([0.34, 0.82, 0.7, 0.55], id: \.self) { w in
        GeometryReader { g in RoundedRectangle(cornerRadius: z(4)).fill(Color.primary.opacity(0.1)).frame(width: g.size.width * w) }.frame(height: z(9))
      }
    }
    .opacity(on.v ? 0.5 : 1)
    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: on.v)
    .onAppear { on.v = true }
  }
}

// MARK: - Memory

struct MemoryPage: View {
  @ObservedObject var memory: Memory
  @ObservedObject var board: Board

  var body: some View {
    ScrollView(showsIndicators: true) {
      VStack(alignment: .leading, spacing: z(20)) {
        Text("Memory").font(.system(size: Zoom.s * 26, weight: .bold, design: .rounded))
        MemoryBody(memory: memory, board: board)
      }
      .padding(.horizontal, z(28)).padding(.top, z(14)).padding(.bottom, z(28))
      .frame(maxWidth: z(720), alignment: .leading).frame(maxWidth: .infinity)
      .background(QuietScroller())
    }
  }
}

/// The memory itself: a few lines every plan carries, for all projects or for one. Settings shows it.
struct MemoryBody: View {
  @ObservedObject var memory: Memory
  @ObservedObject var board: Board
  @StateObject private var scope = Box("")

  var body: some View {
    let book = memory.book(scope.v)
    VStack(alignment: .leading, spacing: z(20)) {
      Text("A few lines that go with every task's plan. Keep it short.").font(.system(size: Zoom.s * 13)).foregroundStyle(.secondary)
      if !board.places.isEmpty { scopes }
      meter(book)
      ForEach(Part.allCases, id: \.self) { p in MemoryPart(memory: memory, scope: scope.v, part: p, lines: book[p]) }
    }
  }

  /// Everything, or one project. A project's plans carry both.
  private var scopes: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: z(4)) {
        tab("", "Every project")
        ForEach(board.places) { p in tab(p.root, p.title) }
      }
    }
  }

  private func tab(_ key: String, _ title: String) -> some View {
    let on = scope.v == key, n = memory.book(key).count
    return Button { if !on { Feel.play(.step) }; scope.v = key } label: {
      HStack(spacing: z(5)) {
        Text(title).font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(on ? Color.primary : Color.secondary)
        if n > 0 { Text("\(n)").font(.system(size: Zoom.s * 11, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary) }
      }
      .padding(.horizontal, z(11)).frame(height: z(26))
      .background { if on { Capsule().fill(Color.primary.opacity(0.12)) } }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }

  private func meter(_ book: Notes) -> some View {
    let used = CGFloat(book.size) / CGFloat(Memory.cap)
    return VStack(alignment: .leading, spacing: z(5)) {
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.primary.opacity(0.08))
          Capsule().fill(used > 0.9 ? Ask.back.color : Color.accentColor).frame(width: max(book.size == 0 ? 0 : z(4), g.size.width * min(used, 1)))
        }
      }
      .frame(height: z(4))
      if used > 0.9 { Text(used >= 1 ? "Full. Remove a line to add one" : "Almost full").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary) }
    }
    .animation(.snappy(duration: 0.2), value: book.size)
  }
}

private struct MemoryPart: View {
  @ObservedObject var memory: Memory
  let scope: String
  let part: Part
  let lines: [String]
  @StateObject private var text = Box("")
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: z(7)) {
      Text(part.title).font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, z(4))
      Card {
        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
          MemoryLine(text: l) { Feel.play(.tap); withAnimation(.snappy(duration: 0.18)) { memory.remove(scope, part, i) } }
        }
        HStack(spacing: z(8)) {
          Image(systemName: "plus").font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(focused ? Color.accentColor : Color.secondary).frame(width: z(14))
          TextField(part.add, text: $text.v).textFieldStyle(.plain).font(.system(size: Zoom.s * 13)).focused($focused).onSubmit(add)
        }
        .padding(.horizontal, z(8)).frame(minHeight: z(34))
      }
    }
  }

  private func add() {
    guard !text.v.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    if memory.add(scope, part, text.v) { text.v = ""; Feel.play(.tap) } else { Feel.play(.failed) }
  }
}

private struct MemoryLine: View {
  let text: String
  let remove: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: z(8)) {
      Circle().fill(Color.secondary.opacity(0.6)).frame(width: z(4), height: z(4)).offset(y: z(-3)).frame(width: z(14))
      Text(text).font(.system(size: Zoom.s * 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      Spacer(minLength: z(8))
      Button(action: remove) {
        Image(systemName: "xmark").font(.system(size: Zoom.s * 8.5, weight: .bold)).foregroundStyle(.secondary)
          .frame(width: z(18), height: z(18)).background(Circle().fill(Color.primary.opacity(0.08)))
      }
      .buttonStyle(.plain).opacity(h.v ? 1 : 0).help("Remove this line")
    }
    .padding(.horizontal, z(8)).padding(.vertical, z(7))
    .background(RoundedRectangle(cornerRadius: z(8)).fill(Color.primary.opacity(h.v ? 0.05 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0, row: true) }
  }
}

/// The agent Perch runs for a task, on the task's page: what it says, and its asks.
private struct TaskRunCard: View {
  @ObservedObject var run: AgentRun
  @ObservedObject private var runs = AgentRuns.shared
  var body: some View { AgentCard(run: run) {}.padding(.horizontal, -z(10)) }
}
