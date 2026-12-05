// The task board. A task is one line of what you want done. Perch writes a short plan for it, you say yes,
// and the plan goes to an agent in a T3 Code chat of its own, in its own worktree. From then on the task moves
// by itself: Perch reads where the chat and its pull request stand, and never asks you to drag anything.
// Perch runs no agent: T3 Code does. Perch keeps the list, the plans and the small memory the plans carry.
import AppKit
import SQLite3
import SwiftUI

/// Where a task stands. The order here is the order of the board, top to bottom.
enum Phase: String, Codable, CaseIterable {
  case needs, review, working, queued, planned, inbox, done

  var label: String {
    switch self {
    case .needs: return "Needs you"
    case .review: return "In review"
    case .working: return "Working"
    case .queued: return "Waiting for a free agent"
    case .planned: return "Planned"
    case .inbox: return "New"
    case .done: return "Done"
    }
  }
  var color: Color {
    switch self {
    case .needs: return Ask.back.color
    case .review: return Ask.new.color
    case .working: return .accentColor
    case .done: return Status.approved.color
    default: return Color.gray.opacity(0.7)
    }
  }
  var icon: String {
    switch self {
    case .needs: return "hand.raised.fill"
    case .review: return "eye.fill"
    case .working: return "bolt.fill"
    case .queued: return "hourglass"
    case .planned: return "list.bullet"
    case .inbox: return "circle.dotted"
    case .done: return "checkmark"
    }
  }
  /// How many of the four steps are behind it: plan, agent, pull request, merged. The next one is where it is now.
  var step: Int {
    switch self {
    case .inbox: return 0
    case .planned, .queued, .working: return 1
    case .needs, .review: return 2
    case .done: return 4
    }
  }
}

/// The model an agent runs on, as T3 Code names it.
struct Engine: Codable, Hashable, Sendable {
  var provider: String
  var model: String
  var options: [String] = []
  /// An agent Perch runs itself over ACP, in place of a T3 Code model.
  static func agent(_ k: AgentKind) -> Engine { Engine(provider: "acp", model: k.rawValue) }
  var agent: AgentKind? { provider == "acp" ? AgentKind(rawValue: model) : nil }
  /// The name as people say it: "opus 5.5", "gpt-6.2-sol".
  var name: String {
    if let a = agent { return a.title }
    var s = model
    if s.hasPrefix("claude-") { s.removeFirst(7) }
    let parts = s.split(separator: "-").map(String.init)
    // Trailing numbers are a version: "opus-5-5" reads "opus 5.5".
    let nums = parts.reversed().prefix { Int($0) != nil }.reversed()
    guard !nums.isEmpty, nums.count < parts.count else { return s }
    return parts.dropLast(nums.count).joined(separator: " ") + " " + nums.joined(separator: ".")
  }
}

/// A project in T3 Code: where a task's agent works.
struct Place: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let root: String
}

struct Todo: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var want: String          // what you typed, kept as you typed it
  var title: String
  var plan = ""
  var place = ""            // the T3 Code project's id
  var placeName = ""
  var root = ""             // its folder, which also names its memory
  var engine: Engine?
  var made = Date()
  var moved = Date()        // when it last changed place on the board
  var phase: Phase = .inbox
  var why = ""              // one quiet line: what is going on
  var thread: String?       // the T3 Code chat, or "acp:" and the session id when Perch runs the agent itself
  var folder: String?       // the worktree Perch made for it
  var branch: String?
  var repo: String?
  var number: Int?
  var prTitle: String?
  var prURL: String?

  /// How many of the four steps are behind it. A task that waits on you before it has a pull request is still with its agent.
  var step: Int { (phase == .needs || phase == .review) && number == nil ? 1 : phase.step }

  /// The pull request's id in Perch's own lists, when Perch follows its repository.
  @MainActor var pr: Int? {
    guard let repo, let number, Repos.all.contains(where: { $0.lowercased() == repo.lowercased() }) else { return nil }
    return Repos.id(Repos.all.first { $0.lowercased() == repo.lowercased() } ?? repo, number)
  }
}

// MARK: - What T3 Code knows

extension T3 {
  /// A chat as the board needs it: is an agent at work, did it stop, does it ask something, and its pull request.
  struct Live: Sendable {
    var busy = false
    var asks = ""        // "user_input" when it asks a question, "command" when it waits for a yes
    var last = ""        // how its last run ended
    var branch = ""
    var repo = "", url = "", state = "", title = "", review = "", checks = ""
    var number = 0
  }

  private static func db() -> OpaquePointer? {
    let file = dir.appendingPathComponent("statev2.sqlite").path
    guard installed, FileManager.default.fileExists(atPath: file) else { return nil }
    var db: OpaquePointer?
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
    sqlite3_busy_timeout(db, 300)
    return db
  }

  /// Where each of these chats stands. A chat that is gone has no entry.
  static func live(_ ids: [String]) -> [String: Live] {
    guard !ids.isEmpty, let db = db() else { return [:] }
    defer { sqlite3_close(db) }
    let sql = """
    select json_extract(t.payload_json,'$.pullRequests'), json_extract(t.payload_json,'$.branch'),
      exists(select 1 from orchestration_v2_projection_runs r where r.thread_id = t.thread_id and r.status in ('running','starting','queued','preparing','waiting')),
      (select r.status from orchestration_v2_projection_runs r where r.thread_id = t.thread_id order by r.ordinal desc limit 1),
      (select q.kind from orchestration_v2_projection_runtime_requests q where q.thread_id = t.thread_id and q.status = 'pending' limit 1)
    from orchestration_v2_projection_threads t where t.thread_id = ?1 and t.deleted_at is null
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [:] }
    defer { sqlite3_finalize(st) }
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    var out: [String: Live] = [:]
    for id in ids {
      sqlite3_reset(st)
      sqlite3_bind_text(st, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      guard sqlite3_step(st) == SQLITE_ROW else { continue }
      var l = Live(busy: sqlite3_column_int(st, 2) != 0, asks: text(4), last: text(3), branch: text(1))
      if let list = try? JSONSerialization.jsonObject(with: Data(text(0).utf8)) as? [[String: Any]] {
        // The one still open, or else the one linked last.
        let snap: ([String: Any]) -> [String: Any] = { $0["snapshot"] as? [String: Any] ?? [:] }
        if let p = list.last(where: { snap($0)["state"] as? String == "open" }) ?? list.last {
          let s = snap(p)
          l.repo = p["repository"] as? String ?? ""; l.number = p["number"] as? Int ?? 0; l.url = p["url"] as? String ?? ""
          l.state = s["state"] as? String ?? ""; l.title = s["title"] as? String ?? ""
          l.review = s["reviewDecision"] as? String ?? ""; l.checks = s["checksState"] as? String ?? ""
        }
      }
      out[id] = l
    }
    return out
  }

  /// The projects in T3 Code, the one used last first.
  static func places() -> [Place] {
    guard let db = db() else { return [] }
    defer { sqlite3_close(db) }
    let sql = """
    select p.project_id, p.title, p.workspace_root from projection_projects p where p.deleted_at is null and p.archived_at is null
    order by (select max(t.updated_at) from orchestration_v2_projection_threads t where json_extract(t.payload_json,'$.projectId') = p.project_id) desc
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [] }
    defer { sqlite3_finalize(st) }
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    var out: [Place] = []
    while sqlite3_step(st) == SQLITE_ROW { out.append(Place(id: text(0), title: text(1), root: text(2))) }
    return out
  }

  /// The models your chats ran on in the last month, the one used most first. Nothing is guessed: a task can
  /// only be sent to a model that T3 Code has already run for you.
  static func engines() -> [Engine] {
    guard let db = db() else { return [] }
    defer { sqlite3_close(db) }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let since = iso.string(from: Date().addingTimeInterval(-30 * 86400))
    let sql = """
    select json_extract(t.payload_json,'$.modelSelection'), count(*) c, max(t.updated_at)
    from orchestration_v2_projection_threads t
    where t.deleted_at is null and json_extract(t.payload_json,'$.lineage.parentThreadId') is null and t.updated_at > ?1
    group by json_extract(t.payload_json,'$.modelSelection.instanceId'), json_extract(t.payload_json,'$.modelSelection.model')
    order by c desc limit 6
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [] }
    defer { sqlite3_finalize(st) }
    sqlite3_bind_text(st, 1, since, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    var out: [Engine] = []
    while sqlite3_step(st) == SQLITE_ROW {
      guard let c = sqlite3_column_text(st, 0), let sel = try? JSONSerialization.jsonObject(with: Data(String(cString: c).utf8)) as? [String: Any],
            let provider = sel["instanceId"] as? String, let model = sel["model"] as? String, !provider.isEmpty, !model.isEmpty else { continue }
      let options = (sel["options"] as? [[String: Any]] ?? []).compactMap { o -> String? in
        guard let id = o["id"] as? String, let v = o["value"] else { return nil }
        if let b = v as? Bool, CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID() { return "\(id)=\(b)" }
        return "\(id)=\(v)"
      }
      out.append(Engine(provider: provider, model: model, options: options))
    }
    return out
  }
}

// MARK: - Memory

/// What a plan carries with it: a few lines you wrote, in three parts. Small on purpose. A short list that is
/// true makes an agent's work better; a long one is not read.
struct Notes: Codable, Equatable {
  var goals: [String] = []
  var rules: [String] = []
  var facts: [String] = []
  var size: Int { (goals + rules + facts).reduce(0) { $0 + $1.count } }
  var count: Int { goals.count + rules.count + facts.count }
  subscript(_ p: Part) -> [String] {
    get { p == .goals ? goals : p == .rules ? rules : facts }
    set { if p == .goals { goals = newValue } else if p == .rules { rules = newValue } else { facts = newValue } }
  }
}

enum Part: String, CaseIterable {
  case goals, rules, facts
  var title: String { self == .goals ? "Goals" : self == .rules ? "Rules" : "Facts" }
  var hint: String {
    switch self {
    case .goals: return "What this is working toward"
    case .rules: return "How the work must be done"
    case .facts: return "Things worth knowing"
    }
  }
  var add: String { self == .goals ? "Add a goal" : self == .rules ? "Add a rule" : "Add a fact" }
}

@MainActor
final class Memory: ObservableObject {
  static let shared = Memory()
  /// One book for everything, under "", and one per project, under its folder.
  @Published var books: [String: Notes] = [:]
  /// The most one book holds, in characters. Past it a line has to go before one can come.
  static let cap = 1200
  private static let file = Config.supportDir.appendingPathComponent("memory.json")

  init() {
    if demo { books = Memory.demoBooks; return }
    if let d = try? Data(contentsOf: Memory.file), let v = try? JSONDecoder().decode([String: Notes].self, from: d) { books = v }
  }
  private func save() {
    guard !demo else { return }
    if let d = try? JSONEncoder().encode(books) { try? d.write(to: Memory.file, options: .atomic) }
  }
  func book(_ scope: String) -> Notes { books[scope] ?? Notes() }
  func room(_ scope: String) -> Int { Memory.cap - book(scope).size }

  /// Adds a line. False when the book is full.
  @discardableResult func add(_ scope: String, _ part: Part, _ line: String) -> Bool {
    let line = line.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    guard !line.isEmpty, line.count <= room(scope) else { return false }
    var b = book(scope)
    b[part].append(line)
    books[scope] = b
    save()
    return true
  }
  func remove(_ scope: String, _ part: Part, _ index: Int) {
    var b = book(scope)
    guard b[part].indices.contains(index) else { return }
    b[part].remove(at: index)
    books[scope] = b
    save()
  }

  /// The lines a plan for this project carries: the general book, then the project's own.
  func lines(for root: String) -> Int { book("").count + (root.isEmpty ? 0 : book(root).count) }
  func text(for root: String) -> String {
    var out: [String] = []
    for p in Part.allCases {
      let lines = book("")[p] + (root.isEmpty ? [] : book(root)[p])
      if !lines.isEmpty { out.append(p.title + ":\n" + lines.map { "- " + $0 }.joined(separator: "\n")) }
    }
    return out.joined(separator: "\n\n")
  }
}

// MARK: - The words

enum Brief {
  /// What the small model is asked when it turns one line into a plan. It has no tools and sees no code:
  /// it only orders what the person already said, so the plan is short and says nothing it cannot know.
  static let planner = """
  You turn one request from a developer into a short plan for a coding agent that will do the work alone.
  You cannot see the code. Do not invent file names, function names or facts. Say only what follows from the request and the notes.

  Write plain, short sentences. No headings inside the fields, no markdown, no filler.

  "title": the task in at most 7 words, as a name, no period.
  "steps": 2 to 5 steps, each one line, in the order to do them. The first step is always to read the code that the task touches.
  "done": one or two lines: what is true when the task is finished, in a way that can be checked.
  "out": one line: what must not be changed, or empty when the request does not say.

  The notes are background the developer wrote for every task. Use them only where they bear on this request.

  Answer with one JSON object and nothing else:
  {"title":"...","steps":["..."],"done":"...","out":"..."}
  """

  static func plan(from o: [String: Any]) -> (title: String, plan: String)? {
    let steps = (o["steps"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard !steps.isEmpty else { return nil }
    var out = "What to do\n" + steps.map { "- " + $0 }.joined(separator: "\n")
    if let d = (o["done"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { out += "\n\nDone when\n" + d }
    if let x = (o["out"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !x.isEmpty { out += "\n\nLeave alone\n" + x }
    return ((o["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), out)
  }

  /// The first message of the task's chat.
  static func message(_ j: Todo, notes: String, branch: String, base: String) -> String {
    var out = "Task: \(j.title)\n\nWhat the human asked for, in their words:\n\n\(j.want)\n\n"
    let plan = j.plan.trimmingCharacters(in: .whitespacesAndNewlines)
    if !plan.isEmpty, plan != j.want { out += "The plan they approved:\n\n\(plan)\n\n" }
    if !notes.isEmpty {
      out += "Background from the project's memory. These are notes the human keeps for every task. Use what bears on this one:\n\n\(notes)\n\n"
    }
    out += """
    How to work. You are in a git worktree of your own, on the new branch `\(branch)`, cut from `\(base)`. Other \
    agents work in this repository at the same time: touch only this worktree, and never switch the branch of \
    another folder. Read the code before you change it. Keep to this task; note anything else you find instead of fixing it.

    When the work is done, check it. If you have Perch's perch_check tool, call it and fix what it flags. Then commit, push, and open a pull request against `\(base.replacingOccurrences(of: "origin/", with: ""))`. \
    Do not merge it. Then end your turn. If the plan turns out wrong, or something blocks you, stop and say what \
    it is instead of guessing: the human sees it on their board and answers here.
    """
    return out
  }

  static func slug(_ s: String) -> String {
    let words = s.lowercased().map { $0.isLetter && $0.isASCII || $0.isNumber ? $0 : " " }
    let parts = String(words).split(separator: " ").prefix(5).joined(separator: "-")
    return String(parts.prefix(36))
  }
}

// MARK: - The board

@MainActor
final class Board: ObservableObject {
  static let shared = Board()
  @Published var all: [Todo] = []
  @Published var drafting: Set<String> = []   // tasks whose plan is being written
  @Published var sending: Set<String> = []    // tasks on their way to an agent
  @Published var places: [Place] = []
  @Published var engines: [Engine] = []
  /// How many agents the board runs at once. More than a few and you review slower than they write.
  static let most = 3
  weak var store: PRStore?
  /// Whether an AI tool is on this Mac to write plans. Read once at start, never while a view is being drawn:
  /// finding the tool reads the shell's settings, and that must not happen in the middle of drawing.
  @Published var hasAI = demo
  private var timer: Timer?
  private var ticks = 0
  private var notices: [Int: String] = [:]
  private static let file = Config.supportDir.appendingPathComponent("tasks.json")

  var canRun: Bool { demo || !engines.isEmpty }
  /// Your projects in Perch, so tasks run with no T3 Code at all.
  private static func ownPlaces() -> [Place] { Projects.load().map { Place(id: "local:" + $0.folder, title: $0.name, root: $0.folder) } }
  /// The agents Perch can run itself, first; then the models your T3 Code chats used, when it is there.
  private static func merge(_ t3: [Engine]?) -> [Engine] { AgentKind.onMac.map(Engine.agent) + (t3 ?? []) }
  /// The project a new task goes to: the one picked last, or the one T3 Code used last.
  var place: Place? {
    let last = UserDefaults.standard.string(forKey: "taskPlace")
    return places.first { $0.id == last } ?? places.first
  }
  func choose(_ p: Place) { UserDefaults.standard.set(p.id, forKey: "taskPlace"); objectWillChange.send() }
  var engine: Engine? {
    guard let d = UserDefaults.standard.data(forKey: "taskEngine"), let e = try? JSONDecoder().decode(Engine.self, from: d),
          engines.contains(where: { $0.provider == e.provider && $0.model == e.model }) else { return engines.first }
    return e
  }
  /// Tasks that wait on you, for the count beside the word Tasks.
  var waiting: Int { all.filter { $0.phase == .needs }.count }

  init() {
    if demo { all = Board.demoList; places = Board.demoPlaces; engines = Board.demoEngines; return }
    if let d = try? Data(contentsOf: Board.file), let v = try? JSONDecoder().decode([Todo].self, from: d) { all = v }
  }

  /// Begins reading T3 Code. Every few seconds while a task is out with an agent, and seldom otherwise.
  func start(_ store: PRStore) {
    self.store = store
    guard !demo, timer == nil else { return }
    hasAI = Assistant.current != nil
    tick()
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
  }

  private func save() {
    guard !demo else { return }
    if let d = try? JSONEncoder().encode(all) { try? d.write(to: Board.file, options: .atomic) }
  }
  func find(_ id: String?) -> Todo? { all.first { $0.id == id } }
  private func change(_ id: String, _ edit: (inout Todo) -> Void) {
    guard let i = all.firstIndex(where: { $0.id == id }) else { return }
    var j = all[i]
    edit(&j)
    if j != all[i] { all[i] = j; save() }
  }
  private func move(_ j: inout Todo, _ phase: Phase, _ why: String) {
    if j.phase != phase { j.phase = phase; j.moved = Date() }
    j.why = why
  }

  // What you do

  /// A new task from one line. Its plan is written at once, so it is ready by the time you look.
  @discardableResult func add(_ want: String, place: Place?) -> Todo? {
    let want = want.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !want.isEmpty else { return nil }
    let first = want.split(separator: "\n").first.map(String.init) ?? want
    var j = Todo(want: want, title: String(first.prefix(70)))
    if let p = place ?? self.place { j.place = p.id; j.placeName = p.title; j.root = p.root }
    j.engine = engine
    all.insert(j, at: 0)
    save()
    Feel.play(.tap)
    draft(j.id)
    return j
  }

  func edit(_ id: String, title: String? = nil, want: String? = nil, plan: String? = nil) {
    change(id) { j in
      if let title { j.title = title }
      if let want { j.want = want }
      if let plan { j.plan = plan; if j.phase == .inbox, !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { move(&j, .planned, "") } }
    }
  }
  func set(_ id: String, place p: Place) { change(id) { $0.place = p.id; $0.placeName = p.title; $0.root = p.root }; choose(p) }
  func set(_ id: String, engine e: Engine) {
    change(id) { $0.engine = e }
    if let d = try? JSONEncoder().encode(e) { UserDefaults.standard.set(d, forKey: "taskEngine") }
  }

  func remove(_ id: String) {
    all.removeAll { $0.id == id }
    if store?.nav.task == id { store?.nav.task = nil }
    save()
  }

  /// Writes the plan. With no AI on this Mac the task keeps your own words, which is a plan too.
  func draft(_ id: String) {
    guard let j = find(id), j.thread == nil, !drafting.contains(id) else { return }
    if demo { return }
    guard let ai = Assistant.current else { return }
    drafting.insert(id)
    let notes = Memory.shared.text(for: j.root)
    let data = "The request:\n\(j.want)" + (notes.isEmpty ? "" : "\n\nThe notes:\n\(notes)")
    Task {
      let answer = await ai.ask(Brief.planner, data, timeout: 60)
      drafting.remove(id)
      guard let answer, let made = Brief.plan(from: answer) else { return }
      change(id) { j in
        // Never over what you wrote while it was thinking.
        guard j.thread == nil, j.plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        j.plan = made.plan
        if !made.title.isEmpty { j.title = made.title }
        move(&j, .planned, "")
      }
    }
  }

  private var running: Int { all.filter { $0.phase == .working }.count + sending.count }

  /// Your yes: the task goes to an agent now, or waits in line when enough of them are at work.
  func send(_ id: String) {
    guard let j = find(id), j.thread == nil, !sending.contains(id) else { return }
    guard !j.place.isEmpty else { store?.flash("Pick a project for this task"); Feel.play(.failed); return }
    if running >= Board.most {
      change(id) { move(&$0, .queued, "\(Board.most) agents are working. This one goes next") }
      Feel.play(.tap)
      return
    }
    launch(id)
  }

  private func launch(_ id: String) {
    guard let j = find(id), j.thread == nil, !sending.contains(id) else { return }
    if demo {
      change(id) { $0.thread = "demo"; move(&$0, .working, "Agent working") }
      Feel.play(.sent)
      return
    }
    guard let e = j.engine ?? engine else { store?.flash("No agent on this Mac to run it. Install Claude Code, Codex or Gemini"); Feel.play(.failed); return }
    sending.insert(id)
    let notes = Memory.shared.text(for: j.root)
    if let kind = e.agent { launchHere(j, kind: kind, engine: e, notes: notes); return }
    Task {
      let base = await Board.base(of: j.root)
      let branch = "perch/" + Brief.slug(j.title) + "-" + String(j.id.prefix(4)).lowercased()
      let text = Brief.message(j, notes: notes, branch: branch, base: base)
      let thread = await T3.start(project: j.place, provider: e.provider, model: e.model, options: e.options, title: j.title, text, worktree: base, branch: branch)
      sending.remove(id)
      if let thread {
        change(id) { $0.thread = thread; $0.branch = branch; $0.engine = e; move(&$0, .working, "Agent working") }
        Feel.play(.sent)
        store?.flash("Sent to an agent: \(j.title)", for: 3)
      } else {
        change(id) { move(&$0, .planned, "T3 Code did not take it. Is it running?") }
        Feel.play(.failed)
        store?.flash("T3 Code did not take the task. Is it running?", for: 4)
      }
    }
  }

  /// Runs the task with an agent Perch talks to itself: a worktree and a branch of its own, made here, and a new
  /// session in it with Perch's tools. The agent runs while Perch runs; after a restart a word to it picks it up again.
  private func launchHere(_ j: Todo, kind: AgentKind, engine e: Engine, notes: String) {
    let id = j.id
    Task {
      let base = await Board.base(of: j.root)
      let branch = "perch/" + Brief.slug(j.title) + "-" + String(j.id.prefix(4)).lowercased()
      let folder = Config.supportDir.appendingPathComponent("worktrees/\((j.root as NSString).lastPathComponent)/\(Brief.slug(j.title))-\(String(j.id.prefix(4)).lowercased())").path
      try? FileManager.default.createDirectory(atPath: (folder as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      // A worktree left by a start that failed is used again, with its branch.
      if !FileManager.default.fileExists(atPath: folder) {
        let made = await run("/usr/bin/git", ["-C", j.root, "worktree", "add", "-b", branch, folder, base], timeout: 60, mergeErr: true)
        guard made.ok else {
          sending.remove(id)
          change(id) { move(&$0, .planned, "Could not make a worktree: " + String(made.out.prefix(80))) }
          Feel.play(.failed)
          return
        }
      }
      let repo = Repos.named(Scan.origin(of: j.root)) ?? ""
      let text = Brief.message(j, notes: notes, branch: branch, base: base)
      change(id) { $0.thread = "acp:"; $0.branch = branch; $0.engine = e; $0.folder = folder; move(&$0, .working, "Starting \(kind.title)") }
      sending.remove(id)
      AgentRuns.shared.start(kind: kind, title: j.title, prID: nil, cwd: folder, session: nil, prompt: text) { sid in
        guard let sid else {
          // It never started: the task can be sent again, into the same worktree.
          self.change(id) { $0.thread = nil; self.move(&$0, .planned, "\(kind.title) did not start. Send it again") }
          return
        }
        self.change(id) { $0.thread = "acp:" + sid }
        if !repo.isEmpty { Writers.shared.started(AgentSession(kind: kind, id: sid, cwd: folder, title: j.title, updated: Date()), repo: repo, branch: branch) }
      }
      Feel.play(.sent)
      store?.flash("\(kind.title) is on it: \(j.title)", for: 3)
    }
  }

  /// True for a task Perch runs itself, with no chat in another app.
  func ownRun(_ j: Todo) -> Bool { j.thread?.hasPrefix("acp:") == true }

  /// The run Perch drives for a task, while it runs.
  func agentRun(of j: Todo) -> AgentRun? {
    guard let t = j.thread, t.hasPrefix("acp:") else { return nil }
    let sid = String(t.dropFirst(4))
    return AgentRuns.shared.all.first { $0.prID == nil && ($0.sessionId == sid || (sid.isEmpty && $0.title == j.title)) }
  }

  /// A word to the agent, from the task's own page. It lands as the chat's next turn.
  func tell(_ id: String, _ text: String) async -> Bool {
    guard let j = find(id), let thread = j.thread else { return false }
    if demo { Feel.play(.sent); return true }
    if thread.hasPrefix("acp:"), let kind = j.engine?.agent, let folder = j.folder {
      let sid = String(thread.dropFirst(4))
      guard !sid.isEmpty, agentRun(of: j)?.busy != true else { store?.flash("\(kind.title) is still working. Say it when it stops"); return false }
      AgentRuns.shared.start(kind: kind, title: j.title, prID: nil, cwd: folder, session: sid, prompt: text)
      change(id) { move(&$0, .working, "Agent working") }
      Feel.play(.sent)
      return true
    }
    let ok = await T3.send(thread, text)
    Feel.play(ok ? .sent : .failed)
    if ok { tick() } else { store?.flash("Could not reach the chat in T3 Code") }
    return ok
  }

  func openChat(_ j: Todo) {
    guard let t = j.thread, t != "demo", !t.hasPrefix("acp:") else { return }
    T3.open(Chat(id: t, title: j.title, updated: Date(), working: false, archived: false))
  }

  /// The branch a new task is cut from: the remote's main one, freshly fetched, or what the folder is on.
  nonisolated private static func base(of root: String) async -> String {
    let git = "/usr/bin/git"
    _ = await run(git, ["-C", root, "fetch", "origin", "--quiet"], timeout: 25)
    let head = await run(git, ["-C", root, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], timeout: 10)
    let name = head.out.trimmingCharacters(in: .whitespacesAndNewlines)
    if head.ok, !name.isEmpty { return name }
    for b in ["origin/main", "origin/master"] where await run(git, ["-C", root, "rev-parse", "--verify", "--quiet", b], timeout: 10).ok { return b }
    return "HEAD"
  }

  // What Perch reads

  private func tick() {
    ticks += 1
    let ids = all.filter { $0.phase != .done }.compactMap(\.thread).filter { !$0.hasPrefix("acp:") }
    applyHere()
    // Projects and models change seldom: once at start, then every minute.
    let lists = ticks % 12 == 1
    // With nothing out, and the lists read, there is nothing to ask.
    guard !ids.isEmpty || lists else { return }
    let t3 = T3.installed
    Task.detached(priority: .utility) {
      let live = t3 ? T3.live(ids) : [:]
      let places = lists ? (t3 ? T3.places() : []) : nil, engines = lists ? (t3 ? T3.engines() : []) : nil
      await MainActor.run {
        if let places {
          let own = Board.ownPlaces().filter { o in !places.contains { Writers.same($0.root, o.root) } }
          let all = places + own
          if all != self.places { self.places = all }
        }
        if let engines { let all = Board.merge(engines); if all != self.engines { self.engines = all } }
        self.apply(live, asked: ids)
      }
    }
  }

  /// Puts every task that is out where its chat and its pull request say it is.
  private func apply(_ live: [String: T3.Live], asked: [String]) {
    var changed = false
    for i in all.indices {
      guard let t = all[i].thread, asked.contains(t), all[i].phase != .done else { continue }
      var j = all[i]
      let was = j.phase
      if let l = live[t] {
        if l.number > 0 { j.repo = l.repo; j.number = l.number; j.prTitle = l.title.isEmpty ? j.prTitle : l.title; j.prURL = l.url }
        let (phase, why) = stand(j, l)
        move(&j, phase, why)
      } else {
        move(&j, .needs, "Its chat is gone from T3 Code")
      }
      guard j != all[i] else { continue }
      all[i] = j
      changed = true
      if j.phase != was { announce(j, from: was) }
    }
    if changed { save() }
    // A place came free: the task that waited longest goes.
    if running < Board.most, let next = all.last(where: { $0.phase == .queued }) { launch(next.id) }
  }

  /// Tasks Perch runs itself: where each stands, from its run and from the pull request on its branch.
  private func applyHere() {
    var changed = false
    for i in all.indices {
      guard let t = all[i].thread, t.hasPrefix("acp:"), all[i].phase != .done else { continue }
      var j = all[i]
      let was = j.phase
      var l = T3.Live()
      l.branch = j.branch ?? ""
      if let r = agentRun(of: j) {
        l.busy = r.busy
        l.asks = r.ask != nil ? "command" : ""
        switch r.state { case .done: l.last = "done"; case .failed: l.last = "failed"; case .stopped: l.last = "interrupted"; default: l.last = "" }
      } else {
        l.last = "interrupted"  // Perch restarted while it ran, or it ran before: a word to it picks it up again
      }
      if j.number == nil, let b = j.branch, let pr = store?.prs.first(where: { $0.head == b }) {
        j.repo = pr.repo; j.number = Repos.number(of: pr.id); j.prTitle = pr.title; j.prURL = pr.url
      }
      let (phase, why) = stand(j, l)
      move(&j, phase, why)
      guard j != all[i] else { continue }
      all[i] = j
      changed = true
      if j.phase != was { announce(j, from: was) }
    }
    if changed { save() }
  }

  /// One task's place, from the facts. A working agent comes first: whatever is wrong, it is on it.
  private func stand(_ j: Todo, _ l: T3.Live) -> (Phase, String) {
    let tag = j.number.map { " on #\($0)" } ?? ""
    if l.asks == "user_input" { return (.needs, "The agent asks you something") }
    if !l.asks.isEmpty { return (.needs, "The agent waits for your yes") }
    if l.busy { return (.working, "Agent working" + tag) }
    if let id = j.pr, let store {
      if store.merged.contains(id) { return (.done, "Merged") }
      if let pr = store.find(id) {
        if pr.conflicting { return (.needs, "Conflicts with \(pr.base)") }
        if pr.ciFailed { return (.needs, "Checks failed") }
        if pr.status == .blocked { return (.needs, pr.note.isEmpty ? "The reviewer asked for changes" : pr.note) }
        if pr.canMerge { return (.needs, "Approved. Ready to merge") }
        if pr.isDraft { return (.review, "Draft pull request") }
        return (.review, pr.status == .approved ? pr.heldWhy : pr.sentAt != nil ? "Waiting for review" : pr.status == .waiting ? (pr.note.isEmpty ? pr.status.label : pr.note) : "Open, not reviewed yet")
      }
    }
    if j.number != nil {
      switch l.state {
      case "merged": return (.done, "Merged")
      case "closed": return (.done, "Closed without merging")
      default:
        if l.review == "CHANGES_REQUESTED" { return (.needs, "The reviewer asked for changes") }
        if l.checks.lowercased().contains("fail") { return (.needs, "Checks failed") }
        if l.review == "APPROVED" { return (.needs, "Approved. Ready to merge") }
        return (.review, "Open, waiting for review")
      }
    }
    switch l.last {
    case "failed": return (.needs, "The agent stopped on an error")
    case "interrupted", "cancelled": return (.needs, "The agent was stopped before it finished")
    case "": return (.working, "Starting")
    default: return (.needs, "The agent finished with no pull request")
    }
  }

  private func announce(_ j: Todo, from was: Phase) {
    guard [.needs, .review, .done].contains(j.phase) else { return }
    if j.phase == .done { Journal.note(.merged) }
    let code = -(notices.count + 1)
    notices[code] = j.id
    let words = j.phase == .done ? "Done: \(j.title)" : j.phase == .review ? "Ready to review: \(j.title)" : "\(j.why): \(j.title)"
    Herald.post(.init(id: code, status: j.phase == .done ? .approved : .waiting, image: nil, tint: j.phase == .done ? nil : j.phase.color,
                      icon: j.phase.icon, words: String(words.prefix(60)), party: j.phase == .done && j.why == "Merged"))
  }
  /// A notice was clicked: the task behind it, when it was one of ours.
  func noticed(_ code: Int) -> String? { notices[code] }
}

// MARK: - Pictures

extension Board {
  static let demoPlaces = [Place(id: "p1", title: "atlas", root: "/demo/atlas"), Place(id: "p2", title: "atlas-api", root: "/demo/atlas-api"), Place(id: "p3", title: "site", root: "/demo/site")]
  static let demoEngines = [Engine(provider: "claudeAgent", model: "claude-opus-5-5"), Engine(provider: "codex", model: "gpt-6.2-sol"), Engine(provider: "claudeAgent", model: "claude-haiku-5-5")]

  static var demoList: [Todo] {
    func job(_ n: Int, _ title: String, _ want: String, _ phase: Phase, _ why: String, _ place: Int = 0, ago: Double, pr: Int? = nil, plan: String = "") -> Todo {
      var j = Todo(id: "demo\(n)", want: want, title: title)
      j.place = demoPlaces[place].id; j.placeName = demoPlaces[place].title; j.root = demoPlaces[place].root
      j.engine = demoEngines[n % 2]
      j.phase = phase; j.why = why; j.plan = plan
      j.made = Date().addingTimeInterval(-ago * 60 - 900); j.moved = Date().addingTimeInterval(-ago * 60)
      if [.working, .needs, .review, .done].contains(phase) { j.thread = "demo"; j.branch = "perch/" + Brief.slug(title) }
      if let pr { j.repo = "acme/" + demoPlaces[place].title; j.number = pr; j.prTitle = title; j.prURL = "https://github.com/acme/\(demoPlaces[place].title)/pull/\(pr)" }
      return j
    }
    let plan = """
    What to do
    - Read how invoices are drawn and where the PDF is built.
    - Add a Download button to each invoice row.
    - Build the PDF on the server from the same data the row shows.
    - Add a test for an invoice with no line items.

    Done when
    Every invoice row downloads a PDF that matches what the row shows, and the tests pass.

    Leave alone
    The invoice numbers and the billing math.
    """
    return [
      job(1, "Invoices download as PDF", "let people download an invoice as a pdf from the invoices page", .needs, "Approved. Ready to merge", ago: 6, pr: 442, plan: plan),
      job(2, "Retry failed webhooks", "webhooks that fail should retry with backoff, max 5 times", .needs, "The agent asks you something", 1, ago: 14, plan: plan),
      job(3, "Search remembers the last filter", "search page should remember last filter per user", .review, "Waiting for review", ago: 48, pr: 447, plan: plan),
      job(4, "Faster cold start of the dashboard", "dashboard cold start is slow, find why and fix", .working, "Agent working", ago: 3, plan: plan),
      job(5, "Dark mode for the pricing page", "pricing page has no dark mode", .working, "Agent working on #451", 2, ago: 21, pr: 451, plan: plan),
      job(6, "Export the audit log as CSV", "admins need to export the audit log as csv", .planned, "", 1, ago: 30, plan: plan),
      job(7, "Empty state for a new workspace", "new workspace shows a blank page, give it an empty state", .inbox, "", ago: 2),
      job(8, "Rate limit the public API", "rate limit public api per key", .done, "Merged", 1, ago: 190, pr: 431, plan: plan),
      job(9, "Fix the timezone in reports", "reports show utc not the user's timezone", .done, "Merged", ago: 1500, pr: 428, plan: plan),
    ]
  }
}

extension Memory {
  static let demoBooks: [String: Notes] = [
    "": Notes(goals: ["Ship the billing rework before the end of the quarter"],
              rules: ["Small pull requests: one concern each", "Every fix comes with a test that fails without it"],
              facts: ["The reviewer reads the description first, so say what changed and why"]),
    "/demo/atlas": Notes(goals: ["Invoices are the next thing customers asked for"],
                         rules: ["Use the design tokens, never a color by hand"],
                         facts: ["PDFs are built on the server, in pdf.ts", "The dashboard is the slowest page"]),
  ]
}
