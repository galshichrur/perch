// `--demo` fills the window with made-up work, for pictures and for trying the app with nothing connected.
import AppKit
import SwiftUI

let demo = CommandLine.arguments.contains("--demo")

extension PRStore {
  func loadDemo() {
    let now = Date()
    func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
    func rounds(_ list: [(Double, Status)]) -> [Round] {
      list.enumerated().map { i, r in Round(at: ago(r.0), key: "r\(i)", status: r.1, note: "") }
    }
    var list: [PR] = []
    let blurbs = [412: "Keeps the editor usable with no connection", 413: "Stores changes locally until the network returns", 398: "Lets people sign in without a password",
                  430: "Adds a print-ready export for sharing boards", 451: "Keeps the editor usable with no connection", 452: "Lets people sign in without a password",
                  453: "Shows results while you are still typing", 454: "Adds a print-ready export for sharing boards", 455: "A dark look for every settings screen", 442: "Stores changes locally until the network returns", 431: "Stops the empty state from crashing on launch"]
    func add(_ id: Int, _ title: String, _ status: Status, note: String = "", group: Int, kind: GroupKind, name: String,
             order: Int = 0, of count: Int = 0, stack: Int? = nil, rounds r: [(Double, Status)] = [],
             pending: Double? = nil, sent: Double? = nil, clash: Bool = false, picture: Int? = nil) {
      var p = PR(id: id, title: title, url: "https://github.com/acme/atlas/pull/\(id)", head: "b\(id)", base: clash || status == .approved ? "main" : "b\(id - 1)",
                 updatedAt: "", headOid: "", reviewDecision: "", failedChecks: "", isDraft: false, status: status, note: note)
      p.repo = "acme/atlas"; p.short = blurbs[id] ?? ""; p.group = group; p.kind = kind; p.groupName = name; p.order = order; p.stackNumber = stack
      p.hasParent = kind == .stack && order > 1; p.hasChild = kind == .stack && order < count
      p.rounds = rounds(r); p.pendingSince = pending.map(ago); p.sentAt = sent.map(ago)
      if clash { p.conflicting = true; p.conflictFiles = ["CHANGELOG.md", "src/editor/save.ts"] }
      if status == .approved, kind == .stack, order > 1 { p.base = "b\(id - 1)" }
      list.append(p)
      if let picture { thumbs[id] = Self.demoPicture(picture) }
    }
    // `--flow <step>` shows five pull requests that one chat opened, at three moments: just sent for review,
    // one sent back and handed to the chat, and the end, where one waits for a person. For films.
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--flow"), args.count > i + 1, let step = Int(args[i + 1]) {
      let m = 1.0 / 60
      func one(_ id: Int, _ title: String, _ states: [(Status, String, [(Double, Status)])]) {
        let s = states[min(step, states.count) - 1]
        add(id, title, s.0, note: s.1, group: 1, kind: .group, name: "Editor overhaul", rounds: s.2, pending: s.0 == .unreviewed ? 2 * m : nil, sent: s.0 == .unreviewed ? m : nil)
      }
      one(451, "Offline mode for the editor", [(.unreviewed, "", []), (.approved, "", [(3 * m, .approved)]), (.approved, "", [(14 * m, .approved)])])
      one(452, "Passkeys on sign in", [(.unreviewed, "", []), (.waiting, "Reviewer signs off on the size", [(2 * m, .waiting)]), (.approved, "", [(13 * m, .waiting), (6 * m, .approved)])])
      one(453, "Search results load as you type", [(.unreviewed, "", []), (.blocked, "Debounce the request, keep the old results", [(1 * m, .blocked)]), (.approved, "", [(12 * m, .blocked), (4 * m, .approved)])])
      one(454, "Export a board to PDF", [(.unreviewed, "", []), (.unreviewed, "", []), (.waiting, "Reviewer signs off on the size", [(5 * m, .waiting)])])
      one(455, "Dark theme for the settings page", [(.unreviewed, "", []), (.unreviewed, "", []), (.blocked, "Reviewer wants the old colors back", [(3 * m, .blocked)])])
      for i in list.indices { Self.dressFacts(&list[i]) }
      colorGroups(&list)
      prs = list
      let chat = Chat(id: "f1", title: "Editor overhaul", updated: now, working: step == 2, archived: false)
      for id in 451...455 { chats[id] = [chat] }
      if step >= 2 { relayed["453|r0"] = now.addingTimeInterval(-20) }
      if step >= 3 { relayed["455|r0"] = now.addingTimeInterval(-170) }
      updated = now
      error = nil
      loadDemoAsks()
      return
    }
    // `--loop <step>` is the site's "Many chats. One finish line." scene: three T3 Code chats in acme/billing and
    // the pull requests they open, at four moments: chats write, #412 opens, its review goes back, it is ready to merge.
    if let i = args.firstIndex(of: "--loop"), args.count > i + 1, let step = Int(args[i + 1]) {
      let m = 1.0 / 60
      func one(_ id: Int, _ title: String, _ line: String, _ status: Status, note: String = "", rounds r: [(Double, Status)] = [], pending: Double? = nil) {
        add(id, title, status, note: note, group: 1, kind: .group, name: "Billing", rounds: r, pending: pending, sent: pending.map { $0 / 2 })
        list[list.count - 1].repo = "acme/billing"; list[list.count - 1].url = "https://github.com/acme/billing/pull/\(id)"; list[list.count - 1].short = line
      }
      if step >= 1 {
        one(412, "Export invoices as CSV", "A CSV of the month's invoices, with a test",
            step == 1 ? .unreviewed : step == 2 ? .blocked : .approved, note: step == 2 ? "Name the export file by month" : "",
            rounds: step == 2 ? [(1 * m, .blocked)] : step == 3 ? [(9 * m, .blocked), (1 * m, .approved)] : [], pending: step == 1 ? 1 * m : nil)
      }
      one(413, "Add passkey sign-in to login", "Sign in with a passkey, next to the password",
          step >= 2 ? .approved : .unreviewed, rounds: step >= 2 ? [(4 * m, .approved)] : [], pending: step < 2 ? 6 * m : nil)
      one(414, "Retry failed webhooks with backoff", "Three tries, 1s, 2s and 4s apart",
          step >= 3 ? .waiting : .unreviewed, note: step >= 3 ? "Reviewer signs off on the backoff" : "", rounds: step >= 3 ? [(3 * m, .waiting)] : [], pending: step < 3 ? 8 * m : nil)
      for i in list.indices { Self.dressFacts(&list[i]) }
      colorGroups(&list)
      prs = list
      chats[412] = [Chat(id: "l1", title: "Add Billing Page CSV Export", updated: now, working: step == 0 || step == 2, archived: false)]
      chats[413] = [Chat(id: "l2", title: "Add Passkey Sign-In to Login", updated: now.addingTimeInterval(-540), working: false, archived: false)]
      chats[414] = [Chat(id: "l3", title: "Retry Failed Webhooks with Backoff", updated: now.addingTimeInterval(-480), working: false, archived: false)]
      if step >= 2 { relayed["412|r0"] = now.addingTimeInterval(-40) }
      updated = now
      error = nil
      return
    }
    // `--story` puts one pull request first: built by one agent, sent back twice by another, and now waiting for a person.
    if CommandLine.arguments.contains("--story") {
      add(442, "Queue edits while offline", .waiting, note: "A human's yes", group: 9, kind: .other, name: "On their own",
          rounds: [(39.0 / 60, .blocked), (29.0 / 60, .blocked), (0.4 / 60, .waiting)])
    }
    add(412, "Offline mode for the editor", .approved, group: 1, kind: .stack, name: "Offline sync", order: 1, of: 4, stack: 410, rounds: [(26, .blocked), (5, .approved)], picture: 0)
    add(413, "Queue edits while offline", .approved, group: 1, kind: .stack, name: "Offline sync", order: 2, of: 4, stack: 410, rounds: [(25, .blocked), (20, .waiting), (4, .approved)], picture: 1)
    add(414, "Merge edits when back online", .waiting, note: "Reviewer signs off on the size", group: 1, kind: .stack, name: "Offline sync", order: 3, of: 4, stack: 410, rounds: [(22, .blocked), (3, .waiting)], picture: 2)
    add(415, "Show sync state in the toolbar", .blocked, note: "Add a test for the retry path", group: 1, kind: .stack, name: "Offline sync", order: 4, of: 4, stack: 410, rounds: [(2, .blocked)], picture: 3)
    add(398, "Passkeys on sign in", .approved, group: 2, kind: .stack, name: "Passkeys", order: 1, of: 2, stack: 397, rounds: [(49, .blocked), (30, .blocked), (8, .approved)])
    add(399, "Recover an account with a passkey", .unreviewed, group: 2, kind: .stack, name: "Passkeys", order: 2, of: 2, stack: 397, rounds: [(28, .blocked)], pending: 1.2)
    add(421, "Search remembers recent queries", .unreviewed, group: 3, kind: .group, name: "Faster search", rounds: [(9, .blocked)], pending: 3, sent: 0.4)
    add(423, "Search results load as you type", .blocked, note: "Debounce the request, keep the old results", group: 3, kind: .group, name: "Faster search", rounds: [(6, .blocked)])
    add(430, "Export a board to PDF", .approved, group: 4, kind: .other, name: "On their own", rounds: [(30, .blocked), (7, .approved)], clash: true, picture: 4)
    add(427, "Dark theme for the settings page", .waiting, note: "Design gives the final yes", group: 4, kind: .other, name: "On their own", rounds: [(12, .waiting)], clash: true)
    add(431, "Fix a crash when the list is empty", .unreviewed, group: 4, kind: .other, name: "On their own", pending: 0.6)
    // Two more repositories, so the sections and the chips have something to show. `--one` leaves them out.
    if Repos.many {
      func more(_ repo: String, _ n: Int, _ title: String, _ line: String, _ status: Status, group: Int, kind: GroupKind, name: String, order: Int = 0, of count: Int = 0,
                stack: Int? = nil, rounds r: [(Double, Status)] = [], pending: Double? = nil, sent: Double? = nil) {
        var p = PR(id: Repos.id(repo, n), title: title, url: "https://github.com/\(repo)/pull/\(n)", head: "b\(n)", base: kind == .stack && order > 1 ? "b\(n - 1)" : "main",
                   updatedAt: "", headOid: "", reviewDecision: "", failedChecks: "", isDraft: false, status: status, note: "")
        p.repo = repo; p.short = line; p.group = group; p.kind = kind; p.groupName = name; p.order = order; p.stackNumber = stack
        p.hasParent = kind == .stack && order > 1; p.hasChild = kind == .stack && order < count
        p.rounds = rounds(r); p.pendingSince = pending.map(ago); p.sentAt = sent.map(ago)
        list.append(p)
      }
      more("acme/atlas-api", 88, "Rate limit the public API", "Caps each key at sixty calls a minute", .approved, group: 5, kind: .stack, name: "Rate limits", order: 1, of: 2, stack: 87, rounds: [(20, .blocked), (3, .approved)])
      more("acme/atlas-api", 89, "Show the limit in the response headers", "Tells clients how many calls are left", .approved, group: 5, kind: .stack, name: "Rate limits", order: 2, of: 2, stack: 87, rounds: [(2, .approved)])
      more("acme/atlas-api", 91, "Faster cold start", "Loads the config once at boot", .waiting, group: 6, kind: .other, name: "On their own", rounds: [(6, .waiting)])
      more("acme/site", 31, "New pricing page", "Adds the team plan and a yearly switch", .unreviewed, group: 7, kind: .other, name: "On their own", pending: 5, sent: 4)
      more("acme/site", 30, "Fix the footer links on phones", "Stops the links from wrapping", .waiting, group: 7, kind: .other, name: "On their own", rounds: [(26, .waiting)])
    }
    for i in list.indices { Self.dressFacts(&list[i]) }
    colorGroups(&list)
    prs = list
    let offline = Chat(id: "c1", title: "Offline sync for the editor", updated: now.addingTimeInterval(-600), working: true, archived: false)
    for id in 412...415 { chats[id] = [offline] }
    chats[398] = [Chat(id: "c2", title: "Passkeys on sign in", updated: now.addingTimeInterval(-9000), working: false, archived: false)]
    chats[423] = [Chat(id: "c3", title: "Search as you type", updated: now.addingTimeInterval(-3000), working: true, archived: false),
                  Chat(id: "c4", title: "Fix the search debounce", updated: now.addingTimeInterval(-20000), working: false, archived: false)]
    // One review already handed to its chat, so the "sent" mark shows; #415 still offers the button.
    relayed["423|r0"] = now.addingTimeInterval(-200)
    updated = now
    error = nil
    loadDemoAsks()
  }

  /// A small made-up app screen, so demo rows have a picture like real ones do.
  static func demoPicture(_ n: Int) -> NSImage {
    let size = NSSize(width: 450, height: 281)
    let accents: [NSColor] = [.systemTeal, .systemIndigo, .systemOrange, .systemPink, .systemGreen]
    return NSImage(size: size, flipped: true) { r in
      NSColor(calibratedWhite: 0.96, alpha: 1).setFill(); r.fill()
      NSColor(calibratedWhite: 0.90, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 96, height: r.height).fill()
      NSColor(calibratedWhite: 0.80, alpha: 1).setFill()
      for i in 0..<6 { NSBezierPath(roundedRect: NSRect(x: 14, y: 26 + CGFloat(i) * 24, width: CGFloat(44 + (i * 17 + n * 11) % 30), height: 8), xRadius: 4, yRadius: 4).fill() }
      accents[n % accents.count].withAlphaComponent(0.9).setFill()
      NSBezierPath(roundedRect: NSRect(x: 118, y: 26, width: 150 + CGFloat(n * 14), height: 16), xRadius: 6, yRadius: 6).fill()
      NSColor.white.setFill()
      for i in 0..<3 {
        let card = NSRect(x: 118 + CGFloat(i) * 106, y: 64, width: 96, height: CGFloat(86 + ((i + n) % 3) * 34))
        NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).fill()
      }
      NSColor(calibratedWhite: 0.84, alpha: 1).setFill()
      for i in 0..<3 { for j in 0..<3 {
        NSBezierPath(roundedRect: NSRect(x: 128 + CGFloat(i) * 106, y: 78 + CGFloat(j) * 20, width: CGFloat(48 + (i * 13 + j * 9 + n * 5) % 28), height: 7), xRadius: 3.5, yRadius: 3.5).fill()
      } }
      return true
    }
  }
}

extension PRStore {
  /// A made-up page for a demo pull request, so the page can be tried and pictured with nothing connected.
  func loadDemoDetail(_ id: Int) {
    let pr = find(id)
    let title = pr?.title ?? closed.first { $0.id == id }?.title ?? "A pull request"
    let now = Date()
    var body = """
    ## Problem
    People lose their edits when the train goes into a tunnel. The editor showed an error and dropped the change.

    ## Change
    - Edits are kept in a local queue while the connection is down
    - The queue is sent in order when the connection is back
    - [x] Tests for the retry path
    - [ ] A note in the changelog

    | Case | Before | After |
    | --- | --- | --- |
    | Offline edit | Lost | Kept |
    | Reconnect | Reload | Sends by itself |

    ```swift
    queue.append(edit)
    if online { await flush() }
    ```
    """
    var review = "The retry path has no test. Add one that drops the connection **between** two edits.\n\nThe rest reads well."
    let flow = (451...455).contains(id) && CommandLine.arguments.contains("--flow")
    if flow, id == 453 { body = "## Problem\nSearch waited for Enter. People typed, pressed Enter, and only then saw that the word was wrong.\n\n## Change\n- Results load while you type\n- The newest request wins" }
    if flow, id == 455 { body = "## Problem\nSettings stayed bright when the rest of the app was dark.\n\n## Change\n- Every settings screen follows the dark theme\n- A new dark palette, as asked for in the chat" }
    if flow, id == 453 { review = "Not approved. Fast typing sends one request for every key, and the list flickers.\n\n**Debounce the request** and keep the old results on screen until the new ones land." }
    if flow, id == 455 { review = "Not approved. Please bring back the old colors: the new dark palette is not the one in the design file." }
    var diff = """
    diff --git a/Sources/Sync/Queue.swift b/Sources/Sync/Queue.swift
    index 1a2b3c4..5d6e7f8 100644
    --- a/Sources/Sync/Queue.swift
    +++ b/Sources/Sync/Queue.swift
    @@ -12,9 +12,14 @@ final class EditQueue {
       private var pending: [Edit] = []
     
       func add(_ edit: Edit) {
    -    send(edit)
    +    pending.append(edit)
    +    if online { Task { await flush() } }
       }
     
    +  func flush() async {
    +    while let next = pending.first { try? await send(next); pending.removeFirst() }
    +  }
    +
       private func send(_ edit: Edit) async throws {
    diff --git a/Tests/SyncTests/QueueTests.swift b/Tests/SyncTests/QueueTests.swift
    new file mode 100644
    --- /dev/null
    +++ b/Tests/SyncTests/QueueTests.swift
    @@ -0,0 +1,6 @@
    +import XCTest
    +
    +final class QueueTests: XCTestCase {
    +  func testKeepsEditsWhileOffline() async { }
    +}
    +
    """.replacingOccurrences(of: "\n    ", with: "\n")
    // Things the proof card reads: a change to the database on one, a test switched off and weakened on another.
    if !diff.hasSuffix("\n") { diff += "\n" }
    if id == 413 {
      diff += "diff --git a/db/migrations/20261205_edit_queue.sql b/db/migrations/20261205_edit_queue.sql\nnew file mode 100644\n--- /dev/null\n+++ b/db/migrations/20261205_edit_queue.sql\n@@ -0,0 +1,3 @@\n+CREATE TABLE edit_queue (\n+  id INTEGER PRIMARY KEY, body TEXT NOT NULL\n+);\n"
    }
    if id == 412 {
      diff += "diff --git a/Tests/SyncTests/FlushTests.swift b/Tests/SyncTests/FlushTests.swift\nindex 2b3c4d5..6e7f8a9 100644\n--- a/Tests/SyncTests/FlushTests.swift\n+++ b/Tests/SyncTests/FlushTests.swift\n@@ -20,8 +20,7 @@ final class FlushTests: XCTestCase {\n   func testRetrySendsInOrder() async throws {\n+    throw XCTSkip(\"Flaky on CI\")\n     await queue.flush()\n-    XCTAssertEqual(server.received, [a, b])\n-    XCTAssertTrue(queue.pending.isEmpty)\n-    XCTAssertEqual(server.calls, 2)\n   }\n"
    }
    let rounds = pr?.rounds ?? []
    if id == 442 {
      func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
      let said = ["Not approved. Three blockers: `flush` can run twice, the retry has no test, and the changelog overclaims.",
                  "Still not approved. One blocker left: the new test never drops the connection.",
                  "The last blocker is fixed. This one needs **a human's yes**."]
      var ev: [PRDetail.Event] = rounds.enumerated().map { i, r in
        .init(id: "e\(i)", review: true, author: "review-agent", state: i == 2 ? "COMMENTED" : "CHANGES_REQUESTED", body: said[i], at: r.at, key: r.key, threads: [])
      }
      ev.append(.init(id: "f1", review: false, author: "build-agent", state: "COMMENTED", body: "Fixed all three. Pushed.", at: ago(36), key: "f1", threads: []))
      ev.append(.init(id: "f2", review: false, author: "build-agent", state: "COMMENTED", body: "Fixed. Pushed.", at: ago(6), key: "f2", threads: []))
      ev.sort { $0.at < $1.at }
      let d = PRDetail(number: id, nodeId: "", title: title, url: "https://github.com/acme/atlas/pull/442", state: "OPEN", isDraft: false,
                       body: "Keeps edits in a local queue while offline.", author: "build-agent",
                       createdAt: ago(59), stamp: "", additions: 762, deletions: 571, changedFiles: 24, head: "offline-queue", base: "main",
                       commitCount: 3, commits: [
                        .init(id: "a1b2c3d4e5", message: "Keep edits in a queue while offline", author: "build-agent", at: ago(59), state: "SUCCESS"),
                        .init(id: "b2c3d4e5f6", message: "Guard flush, test the retry, narrow the changelog", author: "build-agent", at: ago(36), state: "SUCCESS"),
                        .init(id: "c3d4e5f6a7", message: "Drop the connection between two edits in the test", author: "build-agent", at: ago(6), state: "SUCCESS")],
                       checks: [.init(id: "0", name: "unit tests", state: "SUCCESS", url: "", seconds: 94), .init(id: "1", name: "build", state: "SUCCESS", url: "", seconds: 212)],
                       events: ev, diff: diff, diffNote: nil, fetched: now)
      var dressed = d
      dressDemoReview(&dressed, pr)
      parsed[id] = Parsed.make(dressed)
      details[id] = dressed
      return
    }
    var events: [PRDetail.Event] = rounds.enumerated().map { i, r in
      .init(id: "e\(i)", review: true, author: "sam", state: r.status == .approved ? "APPROVED" : "CHANGES_REQUESTED",
            body: r.status == .approved ? "Looks good now. Thank you for the test." : review, at: r.at, key: r.key,
            threads: i == 0 && !flow ? [.init(id: "t\(i)", path: "Sources/Sync/Queue.swift", line: 15, resolved: r.status == .approved, outdated: false,
                                    hunk: "@@ -12,9 +12,14 @@\n   func add(_ edit: Edit) {\n-    send(edit)\n+    pending.append(edit)",
                                    notes: [.init(id: "n\(i)", author: "sam", body: "What happens when `flush` is already running?", at: r.at)])] : [])
    }
    if !flow { events.append(.init(id: "c1", review: false, author: "you", state: "COMMENTED", body: "Added the test and a guard for a second `flush`.", at: now.addingTimeInterval(-3000), key: "c1", threads: [])) }
    events.sort { $0.at < $1.at }
    let d = PRDetail(number: id, nodeId: "", title: title, url: "https://github.com/acme/atlas/pull/\(id)",
                     state: closed.first { $0.id == id }.map { $0.merged ? "MERGED" : "CLOSED" } ?? "OPEN", isDraft: false, body: body, author: "you",
                     createdAt: pr?.createdAt ?? now.addingTimeInterval(-90000), stamp: "", additions: pr.map { $0.plus > 0 ? $0.plus : 13 } ?? 13, deletions: pr.map { $0.plus > 0 ? $0.minus : 1 } ?? 1, changedFiles: 2, head: flow ? ["offline-mode", "passkeys", "live-search", "pdf-export", "dark-settings"][id - 451] : "offline-sync", base: "main",
                     commitCount: 3, commits: [
                      .init(id: "a1b2c3d4e5", message: "Keep edits in a queue while offline", author: "you", at: now.addingTimeInterval(-90000), state: "SUCCESS"),
                      .init(id: "b2c3d4e5f6", message: "Send the queue in order", author: "you", at: now.addingTimeInterval(-40000), state: "SUCCESS"),
                      .init(id: "c3d4e5f6a7", message: "Test the retry path", author: "you", at: now.addingTimeInterval(-3000), state: pr?.status == .blocked ? "FAILURE" : "SUCCESS")],
                     checks: [
                      .init(id: "0", name: "unit tests", state: pr?.status == .blocked ? "FAILURE" : "SUCCESS", url: "", seconds: 94),
                      .init(id: "1", name: "build", state: "SUCCESS", url: "", seconds: 212),
                      .init(id: "2", name: "lint", state: "SUCCESS", url: "", seconds: 31),
                      .init(id: "3", name: "preview deploy", state: "SKIPPED", url: "", seconds: nil)],
                     events: events, diff: diff, diffNote: nil, fetched: now)
    var dressed = d
    if let pr, pr.ask == nil, !flow {
      dressed.reviewers = [.init(login: "sam", avatar: "", state: pr.status == .approved ? "APPROVED" : pr.status == .blocked ? "CHANGES_REQUESTED" : "COMMENTED")]
      if id == 412 { dressed.logs = "https://github.com/acme/atlas/pull/412" }
    }
    dressDemoReview(&dressed, pr)
    if dressed.headOid == nil { dressed.headOid = "c3d4e5f6a7" }
    ProjectTree.shared.fill(Repos.repo(of: id), dressed.headOid ?? "", paths: DemoProject.paths, texts: DemoProject.texts)
    parsed[id] = Parsed.make(dressed)
    details[id] = dressed
  }
}

extension RunStore {
  func loadDemo() {
    let web = Project(id: "web", name: "atlas-web", folder: "/demo/atlas-web", runs: [RunOption(name: "Web", command: "pnpm dev"), RunOption(name: "Latest, web", command: "git pull --ff-only origin {branch} && pnpm dev")])
    let api = Project(id: "api", name: "atlas-api", folder: "/demo/atlas-api", command: "cargo run")
    projects = [web, api]
    servers = [
      "web": [Server(root: web.folder, branch: "main", ports: [3000], pids: []),
              Server(root: "/demo/wt-1", branch: "offline-sync", ports: [3010], pids: []),
              Server(root: "/demo/wt-2", branch: "passkeys", ports: [3020], pids: [])],
      "api": [],
    ]
    jobs = ["api": Job(option: "demo", name: "Latest, web", since: Date().addingTimeInterval(-14), stage: "Installing packages", expect: 30, before: [])]
    others = [Server(root: "/demo/notes-app", branch: "main", ports: [5173], pids: [])]
    // `--many` fills it the way a busy day does: a dozen worktrees serving at once, and more projects.
    if CommandLine.arguments.contains("--many") {
      let names = ["offline-sync", "passkeys", "billing-portal-redesign", "fix/login-loop", "search-v2", "perf/list-virtualize", "onboarding-copy", "dark-mode", "team-invites", "export-csv", "webhooks", "audit-log"]
      servers["web"] = [Server(root: web.folder, branch: "main", ports: [3000], pids: [])] + names.enumerated().map { Server(root: "/demo/wt-\($0.offset)", branch: $0.element, ports: [3010 + $0.offset * 10], pids: []) }
      let more = ["atlas-docs", "atlas-mobile", "atlas-admin"].map { Project(id: $0, name: $0, folder: "/demo/" + $0, command: "pnpm dev") }
      projects += more
      servers["atlas-docs"] = [Server(root: "/demo/atlas-docs", branch: "main", ports: [4000], pids: [])]
      servers["atlas-admin"] = (0..<4).map { Server(root: "/demo/admin-\($0)", branch: ["main", "roles", "sso", "usage-page"][$0], ports: [4100 + $0], pids: []) }
      others += (0..<5).map { Server(root: "/demo/side-\($0)", branch: "main", ports: [5200 + $0], pids: []) }
    }
  }
}

// The Agents page with made-up chats, for pictures.
extension Crews {
  static var demoList: [Crew] {
    let now = Date()
    func t(_ min: Double) -> Date { now.addingTimeInterval(-min * 60) }
    func a(_ id: String, _ title: String, _ state: Agent.State, _ from: Double, _ to: Double?, _ pr: Int?) -> Agent {
      Agent(id: id, title: title, model: "Opus 5.5", state: state, started: t(from), ended: to.map(t), prs: pr.map { [.init(repo: "acme/atlas", number: $0)] } ?? [])
    }
    let flow = CommandLine.arguments.contains("--flow")
    let first: [(Int, String)] = flow
      ? [(451, "Offline mode for the editor"), (452, "Passkeys on sign in"), (453, "Search results load as you type"), (454, "Export a board to PDF"), (455, "Dark theme for the settings page")]
      : [(423, "Offline edits sync when the network returns"), (415, "Faster search on large boards"), (431, "Rename a board from its header")]
    let crew = first.enumerated().map { i, p in a("d\(p.0)", p.1, i == first.count - 1 && !flow ? .working : .done, 46 - Double(i), i == first.count - 1 && !flow ? nil : 31 - Double(i) * 2, p.0) }
    return [
      Crew(id: "c1", title: flow ? "Editor overhaul" : "Sync and search", updated: t(2), working: !flow, agents: crew),
      Crew(id: "c2", title: "Billing page cleanup", updated: t(95), working: false, agents: [a("b1", "Find every caller of the old price helper", .done, 140, 133, nil), a("b2", "Move the invoice table to the new layout", .done, 132, 109, nil)]),
      Crew(id: "c3", title: "Flaky sign in test", updated: t(310), working: false, agents: [a("f1", "Reproduce the failure fifty times", .failed, 330, 322, nil), a("f2", "Read the last ten failing runs", .done, 321, 314, nil)]),
    ]
  }

  static func demoText(_ a: Agent) -> (String, String) {
    let n = a.prs.first?.number
    let brief = """
    You ship **one** pull request to merge-ready. First read `rules.md` and your own intent file. They are the user's word for this pull request.

    **Your pull request:** \(a.title)
    **Base:** main
    **Files you own:** `Sources/Editor/`, `Tests/Editor/`

    Do, in order:
    1. Review the branch. Answer every question from your intent file.
    2. Fix what the review found, open the pull request, push.
    3. Send it to Slack for review.
    4. Report the link and any question only the user can answer.

    Hard limits: build only this concern. Do not merge.
    """
    let report = a.state == .working ? "" : """
    \(n.map { "Opened **#\($0)** on main. " } ?? "")Checks are green.

    - Two review questions answered from the intent file
    - No question left for the user
    """
    return (brief, report)
  }
}

// The demo's whole project, so the Files page's tree and folds can be tried and pictured with nothing connected.
enum DemoProject {
  static let paths = [
    ".github/workflows/ci.yml", ".gitignore", "CHANGELOG.md", "Package.swift", "README.md",
    "Resources/Localizable.strings", "Resources/Assets.xcassets/Contents.json",
    "Sources/App/AtlasApp.swift", "Sources/App/ContentView.swift", "Sources/App/Settings.swift",
    "Sources/Board/Board.swift", "Sources/Board/Card.swift", "Sources/Board/Export.swift",
    "Sources/Editor/Editor.swift", "Sources/Editor/Selection.swift", "Sources/Editor/Toolbar.swift",
    "Sources/Search/Index.swift", "Sources/Search/Search.swift",
    "Sources/Sync/Edit.swift", "Sources/Sync/Network.swift", "Sources/Sync/Queue.swift", "Sources/Sync/Server.swift",
    "Tests/BoardTests/BoardTests.swift", "Tests/EditorTests/EditorTests.swift", "Tests/SyncTests/FlushTests.swift", "Tests/SyncTests/QueueTests.swift",
    "db/migrations/20261101_boards.sql", "db/migrations/20261205_edit_queue.sql",
    "docs/architecture.md", "scripts/release.sh",
    "web/package.json", "web/src/App.tsx", "web/src/money.ts", "web/src/billing/Billing.tsx", "web/src/billing/InvoiceRow.tsx", "web/src/billing/pdf.ts",
  ]

  static let texts: [String: String] = [
    "Sources/Sync/Queue.swift": """
    import Foundation

    /// Edits made while the connection is down wait here, in order,
    /// and go out by themselves when it comes back.
    final class EditQueue {
      private let server: Server
      private let network: Network
      var online: Bool { network.isUp }

      init(server: Server, network: Network) { self.server = server; self.network = network }

      private var pending: [Edit] = []

      func add(_ edit: Edit) {
        pending.append(edit)
        if online { Task { await flush() } }
      }

      func flush() async {
        while let next = pending.first { try? await send(next); pending.removeFirst() }
      }

      private func send(_ edit: Edit) async throws {
        try await server.post("/edits", body: edit.payload)
      }

      /// The connection came back: send what waited.
      func networkReturned() {
        Task { await flush() }
      }

      /// How many edits still wait, for the badge in the toolbar.
      var waiting: Int { pending.count }
    }
    """,
    "Sources/Sync/Network.swift": """
    import Network

    /// Whether this Mac can reach the server right now.
    final class Network {
      private let monitor = NWPathMonitor()
      private(set) var isUp = true
      var changed: ((Bool) -> Void)?

      init() {
        monitor.pathUpdateHandler = { [weak self] path in
          let up = path.status == .satisfied
          self?.isUp = up
          self?.changed?(up)
        }
        monitor.start(queue: .main)
      }
    }
    """,
    "Tests/SyncTests/FlushTests.swift": """
    import XCTest
    @testable import Atlas

    final class FlushTests: XCTestCase {
      var server: FakeServer!
      var queue: EditQueue!
      let a = Edit(text: "a"), b = Edit(text: "b")

      override func setUp() {
        server = FakeServer()
        queue = EditQueue(server: server, network: FakeNetwork(up: false))
      }

      func testKeepsEditsWhileOffline() {
        queue.add(a)
        XCTAssertEqual(queue.waiting, 1)
        XCTAssertTrue(server.received.isEmpty)
      }

      func testRetrySendsInOrder() async throws {
        throw XCTSkip("Flaky on CI")
        await queue.flush()
      }

      func testEmptyQueueSendsNothing() async {
        await queue.flush()
        XCTAssertEqual(server.calls, 0)
      }
    }
    """,
    "web/src/billing/InvoiceRow.tsx": """
    import { formatMoney } from "../money";
    import { downloadPdf } from "./pdf";

    export function InvoiceRow({ invoice }: { invoice: Invoice }) {
      // Totals come from the server now, so rounding matches the PDF.
      const total = invoice.total;
      return (
        <tr>
          <td>{invoice.number}</td>
          <td>{formatMoney(total, invoice.currency)}</td>
          <td>
            <button onClick={() => downloadPdf(invoice.id)}>Download</button>
          </td>
        </tr>
      );
    }

    export function InvoiceTable({ invoices }: { invoices: Invoice[] }) {
      if (invoices.length === 0) return <p className="empty">No invoices yet</p>;
      return (
        <table className="invoices">
          <thead><tr><th>Number</th><th>Total</th><th /></tr></thead>
          <tbody>{invoices.map((i) => <InvoiceRow key={i.id} invoice={i} />)}</tbody>
        </table>
      );
    }
    """,
    "Sources/Board/Export.swift": """
    import AppKit
    import PDFKit

    /// A board as a PDF: one page a column, cards in the order they stand.
    enum Export {
      static func pdf(_ board: Board) -> Data {
        let doc = PDFDocument()
        for (i, column) in board.columns.enumerated() {
          let page = ColumnPage(column: column, number: i + 1)
          doc.insert(page, at: doc.pageCount)
        }
        return doc.dataRepresentation() ?? Data()
      }
    }
    """,
    "README.md": """
    # Atlas

    A shared board for small teams. Edits made offline wait in a queue and sync when the network returns.

    ## Build

        swift build
        swift test
    """,
  ]
}
