// T3 Code: the chats where agents wrote the pull requests. T3 Code keeps, on this Mac, which chat made which
// pull request. Perch reads that, never writes it, and opens a chat with T3 Code's own link.
// It is all optional: with no T3 Code on the Mac, or a version whose records look different, nothing shows.
import AppKit
import SQLite3
import SwiftUI

struct Chat: Identifiable, Equatable {
  let id: String
  let title: String
  let updated: Date
  let working: Bool   // an agent is running in it right now
  let archived: Bool
}

enum T3 {
  /// Where T3 Code keeps its records. T3CODE_HOME moves it, the way it does for T3 Code itself.
  static var home: URL {
    ProcessInfo.processInfo.environment["T3CODE_HOME"].map { URL(fileURLWithPath: $0) }
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".t3")
  }
  static var dir: URL { home.appendingPathComponent("userdata") }
  /// Fast check without LaunchServices XPC round-trip when T3 Code's DB or app bundle is present on disk.
  static let installed: Bool = {
    let fm = FileManager.default
    if fm.fileExists(atPath: dir.appendingPathComponent("statev2.sqlite").path)
      || fm.fileExists(atPath: "/Applications/T3 Code (Beta).app")
      || fm.fileExists(atPath: "/Applications/T3 Code.app") {
      return true
    }
    return NSWorkspace.shared.urlForApplication(toOpen: URL(string: "t3code://threads")!) != nil
  }()

  /// The bundled `t3` command, when it is on this Mac. It is how Perch speaks to a chat: nothing else does.
  static var cli: String? {
    let p = home.appendingPathComponent("bin/t3").path
    return FileManager.default.isExecutableFile(atPath: p) ? p : nil
  }

  static func open(_ chat: Chat) {
    guard let env = try? String(contentsOf: dir.appendingPathComponent("environment-id"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          !env.isEmpty, let url = URL(string: "t3code://threads/\(env)/\(chat.id)") else { return }
    if selfTestLog != nil { selfTestLog!.append(url.absoluteString); return }
    NSWorkspace.shared.open(url)
  }

  /// Hands one message to a chat. A busy chat gets it as its next turn: nothing it is doing is interrupted.
  /// The message goes in on standard input, so its own text is never read as a command. Returns true when
  /// T3 Code took it. Perch only ever sends; it never writes T3 Code's own records.
  static func send(_ threadId: String, _ message: String) async -> Bool {
    guard !threadId.isEmpty else { return false }
    if selfTestLog != nil { selfTestLog!.append("t3 send \(threadId)"); return true }
    guard let cli else { return false }
    let r = await run(cli, ["thread", "send", threadId, "-"], stdin: message, timeout: 45, mergeErr: true, env: ["T3CODE_HOME": home.path])
    // The CLI can exit zero while saying the thread is gone or the server is down. Take it only on a clean run.
    let said = r.out.lowercased()
    return r.ok && !said.contains("not found") && !said.contains("error") && !said.contains("no running")
  }

  /// Starts a new chat in a project and hands it its first message. Returns the chat's id, or nil when T3 Code did not take it.
  static func start(project: String, provider: String, model: String, options: [String], title: String, _ message: String) async -> String? {
    guard !project.isEmpty, !provider.isEmpty, !model.isEmpty, let cli else { return nil }
    if selfTestLog != nil { selfTestLog!.append("t3 start \(title)"); return "test" }
    // An option the model does not know makes the whole start fail, so a second try goes without them.
    for opts in options.isEmpty ? [[]] : [options, []] {
      let args = ["thread", "start", project, "-", "--title", title, "--provider", provider, "--model", model, "--json"] + opts.flatMap { ["--option", $0] }
      let r = await run(cli, args, stdin: message, timeout: 45, mergeErr: true, env: ["T3CODE_HOME": home.path])
      if r.ok, let from = r.out.firstIndex(of: "{"), let o = try? JSONSerialization.jsonObject(with: Data(r.out[from...].utf8)) as? [String: Any],
         let id = o["threadId"] as? String, !id.isEmpty { return id }
    }
    return nil
  }

  /// What a chat runs on and whether an agent works in it right now, read fresh. Nil when the chat is gone.
  static func state(of threadId: String) -> (project: String, provider: String, model: String, options: [String], busy: Bool)? {
    let file = dir.appendingPathComponent("statev2.sqlite").path
    var db: OpaquePointer?
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 300)
    let sql = """
    select json_extract(t.payload_json,'$.projectId'), json_extract(t.payload_json,'$.modelSelection'),
      exists(select 1 from orchestration_v2_projection_runs r where r.thread_id = t.thread_id and r.status in ('running','starting','queued','preparing','waiting'))
    from orchestration_v2_projection_threads t where t.thread_id = ?1 and t.deleted_at is null
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
    defer { sqlite3_finalize(st) }
    sqlite3_bind_text(st, 1, threadId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    guard sqlite3_step(st) == SQLITE_ROW else { return nil }
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    let sel = (try? JSONSerialization.jsonObject(with: Data(text(1).utf8)) as? [String: Any]) ?? [:]
    let options = (sel["options"] as? [[String: Any]] ?? []).compactMap { o -> String? in
      guard let id = o["id"] as? String, let v = o["value"] else { return nil }
      if let b = v as? Bool, CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID() { return "\(id)=\(b)" }
      return "\(id)=\(v)"
    }
    return (text(0), sel["instanceId"] as? String ?? "", sel["model"] as? String ?? "", options, sqlite3_column_int(st, 2) != 0)
  }

  /// The chats behind each pull request of one repository. A chat belongs to a pull request it is linked to,
  /// or whose branch it works on. Chats that are only helpers of another chat are left out.
  static func chats(repo: String, heads: [Int: String]) -> [Int: [Chat]] {
    let file = dir.appendingPathComponent("statev2.sqlite").path
    guard installed, FileManager.default.fileExists(atPath: file) else { return [:] }
    var db: OpaquePointer?
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [:] }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 300)
    let sql = """
    select t.thread_id, t.title, t.updated_at, t.archived_at is not null,
      json_extract(t.payload_json,'$.pullRequests'), json_extract(t.payload_json,'$.branch'),
      exists(select 1 from orchestration_v2_projection_runs r where r.thread_id = t.thread_id and r.status in ('running','starting','queued','preparing','waiting'))
    from orchestration_v2_projection_threads t
    where t.deleted_at is null and json_extract(t.payload_json,'$.lineage.parentThreadId') is null
      and (json_type(t.payload_json,'$.pullRequests[0]') is not null or json_extract(t.payload_json,'$.branch') is not null)
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [:] }
    defer { sqlite3_finalize(st) }
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    let want = repo.lowercased()
    let byHead = Dictionary(heads.filter { !["main", "master", "develop"].contains($0.value) }.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
    var out: [Int: [Chat]] = [:]
    while sqlite3_step(st) == SQLITE_ROW {
      let chat = Chat(id: text(0), title: text(1), updated: fastISO8601(text(2)) ?? .distantPast,
                      working: sqlite3_column_int(st, 6) != 0, archived: sqlite3_column_int(st, 3) != 0)
      var numbers: Set<Int> = []
      let prJson = text(4)
      if !prJson.isEmpty, let list = try? JSONSerialization.jsonObject(with: Data(prJson.utf8)) as? [[String: Any]] {
        for p in list where (p["repository"] as? String)?.lowercased() == want { if let n = p["number"] as? Int, heads[n] != nil { numbers.insert(n) } }
      }
      let br = text(5)
      if !br.isEmpty, let n = byHead[br] { numbers.insert(n) }
      for n in numbers { out[n, default: []].append(chat) }
    }
    // The one that is working first, then the one touched last. Put-away chats go to the end.
    return out.mapValues { $0.sorted { ($0.working ? 0 : 1, $0.archived ? 1 : 0, $1.updated) < ($1.working ? 0 : 1, $1.archived ? 1 : 0, $0.updated) } }
  }
  /// Single-connection batch read across multiple repositories.
  static func chatsBatch(_ lists: [(repo: String, heads: [Int: String])]) -> [Int: [Chat]] {
    let active = lists.filter { !$0.heads.isEmpty }
    guard !active.isEmpty, installed else { return [:] }
    let file = dir.appendingPathComponent("statev2.sqlite").path
    guard FileManager.default.fileExists(atPath: file) else { return [:] }
    var db: OpaquePointer?
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [:] }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 300)
    let sql = """
    select t.thread_id, t.title, t.updated_at, t.archived_at is not null,
      json_extract(t.payload_json,'$.pullRequests'), json_extract(t.payload_json,'$.branch'),
      exists(select 1 from orchestration_v2_projection_runs r where r.thread_id = t.thread_id and r.status in ('running','starting','queued','preparing','waiting'))
    from orchestration_v2_projection_threads t
    where t.deleted_at is null and json_extract(t.payload_json,'$.lineage.parentThreadId') is null
      and (json_type(t.payload_json,'$.pullRequests[0]') is not null or json_extract(t.payload_json,'$.branch') is not null)
    """
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [:] }
    defer { sqlite3_finalize(st) }
    func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
    var repoHeads: [String: (repo: String, heads: [Int: String])] = [:]
    var byHead: [String: [Int]] = [:]
    for (repo, heads) in active {
      repoHeads[repo.lowercased()] = (repo, heads)
      for (num, br) in heads where !["main", "master", "develop"].contains(br) {
        byHead[br, default: []].append(Repos.id(repo, num))
      }
    }
    var out: [Int: [Chat]] = [:]
    while sqlite3_step(st) == SQLITE_ROW {
      let chat = Chat(id: text(0), title: text(1), updated: fastISO8601(text(2)) ?? .distantPast,
                      working: sqlite3_column_int(st, 6) != 0, archived: sqlite3_column_int(st, 3) != 0)
      var ids: Set<Int> = []
      let prJson = text(4)
      if !prJson.isEmpty, let list = try? JSONSerialization.jsonObject(with: Data(prJson.utf8)) as? [[String: Any]] {
        for p in list {
          guard let r = (p["repository"] as? String)?.lowercased(), let entry = repoHeads[r],
                let n = p["number"] as? Int, entry.heads[n] != nil else { continue }
          ids.insert(Repos.id(entry.repo, n))
        }
      }
      let br = text(5)
      if !br.isEmpty, let matched = byHead[br] { for id in matched { ids.insert(id) } }
      for id in ids { out[id, default: []].append(chat) }
    }
    return out.mapValues { $0.sorted { ($0.working ? 0 : 1, $0.archived ? 1 : 0, $1.updated) < ($1.working ? 0 : 1, $1.archived ? 1 : 0, $0.updated) } }
  }
}

/// The words Perch puts around a review before it hands it to the chat. Short: the agent in the chat knows
/// its own job and what its human asked for. Perch only says which pull request it is and what the reviewer
/// wrote, then lets the agent decide whether to change the code or to say why it should stay.
enum Relay {
  static func prompt(number: Int, repo: String, note: String, body: String) -> String {
    let said = body.trimmingCharacters(in: .whitespacesAndNewlines)
    var out = "The reviewer just replied on pull request #\(number) in \(repo), the one you opened in this conversation.\n\n"
    out += "Their message:\n\n" + (said.isEmpty ? "(no words, a plain request for changes)" : said) + "\n\n"
    if !note.isEmpty { out += "Perch reads this as still needing: \(note)\n\n" }
    out += """
    Decide what to do. If it asks for a change you agree with, make it on this branch and push; the reviewer \
    looks again on its own. If you think the reviewer is wrong and what your human asked for backs you, say so \
    on the pull request instead of changing the code, and leave it for them. Do not touch anything the reviewer \
    marked non-blocking, optional or a nit unless you are already in that code.

    Then end your turn. Do not wait for the next review and do not check the pull request again: Perch watches \
    it and sends the reviewer's next message here. Perch's perch_check tool, when you have it, checks your \
    change before you push.
    """
    return out
  }

  /// A pull request that conflicts with its base, for the chat or session that wrote it.
  static func conflicts(number: Int, repo: String, head: String, base: String) -> String {
    """
    Pull request #\(number) in \(repo), the one you opened in this conversation, now conflicts with `\(base)`.

    Bring branch `\(head)` up to date: fetch, rebase it onto `origin/\(base)`, and resolve each conflict so both \
    sides keep working. Run the tests, and Perch's perch_check tool when you have it, then push with \
    `--force-with-lease`. Do not merge the pull request. If a conflict needs a decision only your human can make, \
    stop and say what it is.

    Then end your turn. Perch watches the pull request and tells you if anything else comes up.
    """
  }

  /// The same review for a chat that starts from nothing: it is told where the branch is and where to read what was asked.
  static func fresh(number: Int, repo: String, title: String, head: String, folder: String, origin: Chat, note: String, body: String) -> String {
    let said = body.trimmingCharacters(in: .whitespacesAndNewlines)
    var out = "A reviewer replied on pull request #\(number) in \(repo): \(title)\n\n"
    out += "The chat that opened it, \"\(origin.title)\", is busy with other work. You handle this review now, on your own, so it does not wait.\n\n"
    out += "Where: branch `\(head)`. " + (folder.isEmpty
      ? "No folder on this Mac has it checked out. Make a git worktree for it outside the project folder and work there. Do not switch the branch of any folder that exists.\n"
      : "It is checked out at \(folder). Work there, and nowhere else.\n")
    out += "What it is for: read the pull request's description and the issue it closes. For more on what the human asked for, read that chat (thread id \(origin.id)) with your thread reading tool. Only read it, never send to it.\n\n"
    out += "Their message:\n\n" + (said.isEmpty ? "(no words, a plain request for changes)" : said) + "\n\n"
    if !note.isEmpty { out += "Perch reads this as still needing: \(note)\n\n" }
    out += """
    Decide what to do. If it asks for a change you agree with, make it on this branch and push; the reviewer \
    looks again on its own. If you think the reviewer is wrong and what the human asked for backs you, say so \
    on the pull request instead of changing the code, and leave it for them. Do not touch anything the reviewer \
    marked non-blocking, optional or a nit unless you are already in that code.

    Other agents work in this repository at the same time. Touch only this branch. If its folder holds changes \
    that are not committed and not yours, leave them and say so instead of going on. Do not merge.

    Then end your turn. Do not wait for the next review and do not check the pull request again: Perch watches \
    it and sends the reviewer's next message to this chat.
    """
    return out
  }
}

extension PRStore {
  /// Reads the chats again, off the main thread. Cheap: one local read.
  func loadChats() {
    guard T3.installed, !demo else { return }
    let ticket = chatRead.begin()
    // Each repository on its own: T3 Code records a pull request by its repository and number.
    let lists = Repos.all.map { repo in (repo, Dictionary(lastList.filter { $0.repo == repo }.map { ($0.number, $0.head) }, uniquingKeysWith: { a, _ in a })) }
    Task.detached(priority: .utility) {
      let all = T3.chatsBatch(lists)
      await MainActor.run { if self.chatRead.owns(ticket), self.chats != all { self.chats = all } }
    }
  }

  /// The chats that every pull request of a group shares: for a stack, the chat that made it.
  func sharedChats(_ group: [PR]) -> [Chat] {
    guard group.count > 1, let first = group.first else { return [] }
    return (chats[first.id] ?? []).filter { c in group.allSatisfy { (chats[$0.id] ?? []).contains { $0.id == c.id } } }
  }
}
