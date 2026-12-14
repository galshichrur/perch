import AppKit
// Perch writes to agents and tools through pipes. One that quit must fail the write, not end Perch.
signal(SIGPIPE, SIG_IGN)

// `--scan` prints what listens from each saved project, and how long the read took.
if CommandLine.arguments.contains("--scan") {
  let t = Date()
  let found = RunStore.find(Projects.load())
  for p in Projects.load() {
    for s in found.mine[p.id] ?? [] { print("\(p.name)|\(s.root)|\(s.branch)|\(s.ports.map(String.init).joined(separator: ","))|windows \(s.windows.count)") }
  }
  for s in found.others { print("(no project)|\(s.root)|\(s.branch)|\(s.ports.map(String.init).joined(separator: ","))") }
  FileHandle.standardError.write("\(Int(Date().timeIntervalSince(t) * 1000)) ms\n".data(using: .utf8)!)
  exit(0)
}

// `--usage` prints what each AI account on this Mac has left, through the same code the sidebar uses.
if CommandLine.arguments.contains("--usage") {
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    let t = Date()
    for a in await Quota.accounts() {
      let s = Date()
      do {
        let u = try await Quota.usage(a.provider)
        print("\(a.provider.title)|\(u.plan ?? "")|" + u.windows.map { "\($0.label) \(Int($0.left.rounded()))%" }.joined(separator: ", ") + "|\(Int(Date().timeIntervalSince(s) * 1000)) ms")
      } catch { print("\(a.provider.title)|failed: \(error.localizedDescription)|\(Int(Date().timeIntervalSince(s) * 1000)) ms") }
    }
    FileHandle.standardError.write("\(Int(Date().timeIntervalSince(t) * 1000)) ms\n".data(using: .utf8)!)
    done.signal()
  }
  done.wait()
  exit(0)
}

// `--mdtest <saved page> <author>` prints how that author's first comment is cut into blocks.
// `--signcheck <app>` says whether the updater would take that build.
if let i = CommandLine.arguments.firstIndex(of: "--signcheck"), CommandLine.arguments.count > i + 1 {
  print(MainActor.assumeIsolated { Updater.sameSigner(URL(fileURLWithPath: CommandLine.arguments[i + 1])) } ? "TAKEN" : "REFUSED")
  exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--mdtest"), CommandLine.arguments.count > i + 2,
   let d = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1])), let page = try? JSONDecoder().decode(PRDetail.self, from: d),
   let e = page.events.first(where: { $0.author.contains(CommandLine.arguments[i + 2]) }) {
  var buf = ""
  buf.reserveCapacity(min(e.body.utf8.count, 512_000))
  for b in Markdown.parse(e.body) {
    let q = b.quoted ? "> " : ""
    switch b.kind {
    case .heading(let n, let t): buf += "\(q)H\(n): \(t.plain)\n"
    case .para(let t): buf += "\(q)P: \(t.plain.prefix(110))\n"
    case .item(_, let m, _, let t): buf += "\(q)\(m) \(t.plain.prefix(100))\n"
    case .code(let c): buf += "\(q)CODE \(c.count) chars\n"
    case .image(let u, _): buf += "\(q)IMAGE \(u.prefix(70))\n"
    case .rule: buf += "\(q)RULE\n"
    case .table(let h, let r): buf += "\(q)TABLE \(h.count)x\(r.count)\n"
    }
  }
  FileHandle.standardOutput.write(Data(buf.utf8))
  exit(0)
}

// `--chats <owner/name> <number:branch>...` prints the T3 Code chats found for those pull requests.
if let i = CommandLine.arguments.firstIndex(of: "--chats"), CommandLine.arguments.count > i + 1 {
  var heads: [Int: String] = [:]
  for a in CommandLine.arguments.dropFirst(i + 2) { let p = a.split(separator: ":", maxSplits: 1); if p.count == 2, let n = Int(p[0]) { heads[n] = String(p[1]) } }
  let t = Date()
  let found = T3.chats(repo: CommandLine.arguments[i + 1], heads: heads)
  for n in heads.keys.sorted() { print("#\(n): " + (found[n] ?? []).map { "\($0.title)\($0.working ? " [working]" : "")" }.joined(separator: " | ")) }
  print("T3 Code installed: \(T3.installed), read in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
  exit(0)
}

// `--slack <pull request link>` sends that pull request to the review channel, as Send to Slack does. Add `--again`
// to post a commit a second time. For a chat that opened the pull request: one line comes back, and the exit code.
// `--mcp` serves Perch's tools to an agent over MCP. See [[PerchMCP]].
if CommandLine.arguments.contains("--mcp") {
  Task.detached { await PerchMCP.serve() }
  dispatchMain()
}
// `--check [folder]` prints what perch_check would tell an agent.
if let i = CommandLine.arguments.firstIndex(of: "--check") {
  print(PerchMCP.check(CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : FileManager.default.currentDirectoryPath))
  exit(0)
}
// `--acp <agent> <folder> [prompt]` lists the agent's sessions for a folder over ACP, or with a prompt starts a new
// session there, prints the reply, then picks the session up again in a new process and asks it once more.
if let i = CommandLine.arguments.firstIndex(of: "--acp"), CommandLine.arguments.count > i + 2, let kind = AgentKind(rawValue: CommandLine.arguments[i + 1]) {
  let folder = CommandLine.arguments[i + 2]
  let ask = CommandLine.arguments.count > i + 3 ? CommandLine.arguments[i + 3] : nil
  let sem = DispatchSemaphore(value: 0)
  Task.detached {
    guard let c = await ACPConn.open(kind, cwd: folder) else { print("could not start \(kind.title)"); sem.signal(); return }
    print("\(kind.title): list \(c.canList), resume \(c.canResume), load \(c.canLoad)")
    if let ask {
      c.onUpdate = { u in if let up = u["update"] as? [String: Any], up["sessionUpdate"] as? String == "agent_message_chunk", let t = (up["content"] as? [String: Any])?["text"] as? String { print(t, terminator: "") } }
      c.onAsk = { a in ((a["options"] as? [[String: Any]])?.first { ($0["kind"] as? String)?.hasPrefix("reject") == true })?["optionId"] as? String }
      guard let sid = await c.newSession(cwd: folder, mcp: PerchTools.servers) else { print("no session"); sem.signal(); return }
      print("session \(sid)")
      print("\nstop:", await c.prompt(sid, ask) ?? "quit")
      c.close()
      guard let again = await ACPConn.open(kind, cwd: folder) else { sem.signal(); return }
      again.onUpdate = c.onUpdate
      let s = AgentSession(kind: kind, id: sid, cwd: folder, title: "", updated: Date())
      print("reopened:", await again.reopen(s, mcp: PerchTools.servers))
      print("\nstop:", await again.prompt(sid, "In one line: what did I ask you a moment ago?") ?? "quit")
      again.close()
    } else {
      for s in await c.sessions(cwd: folder) { print(s.updated, s.id, s.title) }
      c.close()
    }
    sem.signal()
  }
  sem.wait()
  exit(0)
}

// `--writer <main folder> <branch>` prints the agent session that wrote a branch, as the pull request page finds it.
if let i = CommandLine.arguments.firstIndex(of: "--writer"), CommandLine.arguments.count > i + 2 {
  let main = CommandLine.arguments[i + 1], head = CommandLine.arguments[i + 2]
  let folders = ([main] + Scan.worktrees(of: main)).filter { Scan.branch(of: $0) == head }
  print("folders on \(head): \(folders)")
  let sem = DispatchSemaphore(value: 0)
  Task.detached {
    let hit = await Writers.find([(1, main, head, folders)], kinds: AgentKind.onMac)[1]
    print(hit.map { "\($0.kind.title) \($0.id) \($0.title) \($0.updated) live \($0.live)" } ?? "none")
    sem.signal()
  }
  sem.wait()
  exit(0)
}

if CommandLine.arguments.dropFirst().first == "--slack" {
  let args = Array(CommandLine.arguments.dropFirst(2))
  let options = Array(args.dropFirst().filter { $0 != "--again" })
  guard let link = args.first, options.isEmpty || (options.count == 2 && options.first == "--channel") else {
    print("Usage: Perch --slack <PR URL> [--channel '#name'] [--again]")
    exit(1)
  }
  Task.detached {
    do {
      print(try await Slack.share(link: link, channel: options.last, again: args.contains("--again")).message)
      exit(0)
    } catch {
      print((error as? SlackSetupError)?.words ?? "Check Slack delivery before retrying.")
      exit(1)
    }
  }
  dispatchMain()
}

// `--clashtest <folder> <head> <base> <mine|both|theirs> [push]` reads the conflicts of two branches of a repository on
// this Mac, prints how many there are and, with `push`, settles them all one way and pushes. For testing on a throwaway repository.
if let i = CommandLine.arguments.firstIndex(of: "--clashtest"), CommandLine.arguments.count > i + 4 {
  let a = CommandLine.arguments
  Task { @MainActor in
    let c = Clashes()
    let pr = PR(id: 1, title: "", url: "", head: a[i + 2], base: a[i + 3], updatedAt: "", headOid: "", reviewDecision: "", failedChecks: "", isDraft: false, status: .approved, note: "")
    let t = Date()
    await c.read(pr, in: a[i + 1])
    print(String(format: "%@ in %.0f ms: %d conflicts in %d files, %d picked from the start, %d files stuck", "\(c.step)", Date().timeIntervalSince(t) * 1000, c.total, c.files.count, c.picked, c.stuck.count))
    for f in c.files { print("  \(f.path): \(f.hunks.count)\(f.why.map { " (" + $0 + ")" } ?? "")") }
    if a.count > i + 5, a[i + 5] == "push", let p = Pick(rawValue: a[i + 4]) {
      c.pickAll(p)
      let t = Date()
      let ok = await c.push()
      print(String(format: "push %@ in %.0f ms: %@", ok ? "ok" : "failed", Date().timeIntervalSince(t) * 1000, "\(c.step)"))
      exit(ok ? 0 : 1)
    }
    exit(0)
  }
  dispatchMain()
}

// `--t3state <chat id>` prints what a chat runs on and whether it is busy. No chat text.
if let i = CommandLine.arguments.firstIndex(of: "--t3state"), CommandLine.arguments.count > i + 1 {
  if let s = T3.state(of: CommandLine.arguments[i + 1]) { print("project \(s.project.isEmpty ? "none" : "ok"), \(s.provider), \(s.model), options \(s.options), busy \(s.busy)") } else { print("no such chat") }
  exit(0)
}

// `--crews` prints how many chats started agents, how many agents, and how long each read took. No chat text.
if CommandLine.arguments.contains("--crews") {
  var t = Date()
  let stamp = T3.crewStamp()
  let a = Date().timeIntervalSince(t) * 1000; t = Date()
  let list = T3.crews()
  let b = Date().timeIntervalSince(t) * 1000; t = Date()
  let text = list.first?.agents.last.map { T3.agentText($0.id) }
  let c = Date().timeIntervalSince(t) * 1000
  let all = list.flatMap(\.agents)
  print("chats \(list.count), agents \(all.count), working \(all.filter { $0.state == .working }.count), with a pull request \(all.filter { !$0.prs.isEmpty }.count), stamp \(stamp.isEmpty ? "none" : "ok")")
  print(String(format: "check %.1f ms, full read %.1f ms, one agent's text %.1f ms (%d + %d characters)", a, b, c, text?.brief.count ?? 0, text?.report.count ?? 0))
  exit(0)
}

// `--asktest` asks each AI tool on this Mac the same review question and prints what came back and how long it took.
if CommandLine.arguments.contains("--asktest") {
  let cases = [("blocked", "REVIEW CHANGES_REQUESTED:\ntldr: close, one thing left. Please add a test for the retry path, then I approve."),
               ("waiting", "COMMENT:\nNothing left for you to change. I will give it a final look for size tomorrow and approve."),
               ("waiting", "REVIEW COMMENTED:\ntldr: the last blocker is fixed on 3fa91c20, and this one is big enough that it needs Sam's yes before approval.\n\nfor agents:\n- the picker now loads through a load-only hook that returns nothing, so the ignored-return blocker is cleared. CI is green on this head.\n- real code is about +566/-547, over the 500-line limit for auto-approving, so Sam has to say yes first.\n- non-blocking: the doc comment that belonged to `useItems` in `queries/items.ts:296-300` now sits above the new hook; move it back.\n- the earlier request-changes review applies to the old head, not this one.")]
  let sem = DispatchSemaphore(value: 0)
  Task.detached {
    for a in Assistant.allCases {
      guard a.installed else { print("\(a.name): not on this Mac"); continue }
      for (want, text) in cases {
        let t = Date()
        let j = await a.ask(verdictInstructions, "<<<OLDER MESSAGE\n(none)\n>>>\n<<<NEWEST MESSAGE\n\(text)\n>>>")
        let todo = (j?["todo"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let got = j == nil ? "no answer" : (todo.isEmpty ? "waiting" : "blocked")
        print("\(a.name) (\(a.model)): wanted \(want), got \(got) in \(String(format: "%.1f", Date().timeIntervalSince(t)))s  \(j.map { String(describing: $0).prefix(110) } ?? "")")
      }
    }
    sem.signal()
  }
  sem.wait()
  exit(0)
}

// `--guidetest <diff file> [title]` writes the review guide of a diff, the way a pull request's page would, and
// prints it. `--plain` stops before the AI.
if let i = CommandLine.arguments.firstIndex(of: "--guidetest"), CommandLine.arguments.count > i + 1 {
  _ = NSApplication.shared
  let args = CommandLine.arguments
  let diff = (try? String(contentsOfFile: args[i + 1], encoding: .utf8)) ?? ""
  let title = args.count > i + 2 && !args[i + 2].hasPrefix("--") ? args[i + 2] : ""
  Task { @MainActor in
    let files = DiffFile.parse(diff)
    var g = Guide.plain(files)
    if !args.contains("--plain"), !g.small, let ai = Assistant.current {
      let t = Date()
      let data = Guide.digest(title: title, body: "", files: files, base: g)
      if let j = await ai.ask(Guide.voice, data, timeout: 150) { g = Guide.merged(g, j, files) }
      print(String(format: "%.0fs via %@, %d chars sent", Date().timeIntervalSince(t), ai.name, data.count))
    }
    let paths = Set(files.map(\.path))
    let placed = g.read.map(\.path) + g.skim.flatMap(\.paths) + g.skip.flatMap(\.paths)
    print("files \(files.count), lines \(g.total), small \(g.small), by AI \(g.byAI)")
    print("every file placed: \(paths.isSubset(of: Set(placed))), unknown paths: \(Set(placed).subtracting(paths).count)")
    print(g.markdown)
    exit(0)
  }
  dispatchMain()
}

// `--missiontest` hands the AI a batch of Slack messages, the way missions would, and prints the cards it wrote.
if CommandLine.arguments.contains("--missiontest") {
  _ = NSApplication.shared
  let msgs: [(String, String, String)] = [
    ("Jess", "Direct message", "can you grab me an iced americano on your way in?? I'm so sleepy"),
    ("Dana", "#engineering", "@Gal can you review my PR for the billing webhook when you get a sec? https://github.com/x/y/pull/88"),
    ("Omer", "#general", "@channel lunch is here in the kitchen 🍕"),
    ("Noa", "Direct message", "thanks!! that fixed it"),
    ("Sam", "Direct message", "pleaseeeee look at the login bug, customers can't sign in on safari"),
    ("Lior", "Group message", "who can send me the Q3 invoice pdf? need it for the accountant today"),
    ("Maya", "#design", "@Gal quick q: do we want the empty state with the illustration or without?"),
    ("Ron", "#random", "lol did anyone see the new apple ad"),
    ("Yoav", "Direct message", "Hi broski"),
    ("Tal", "Direct message", "hey you around?"),
    ("Dana", "Thread in #cabinet-dev", "left a few comments, the retry loop needs a cap"),
    ("Omer", "Thread in #cabinet-dev", "approved 🚀"),
    ("Noa", "#cabinet-dev", "deployed the new build to staging, your invoice fix is in"),
    ("Yuli", "Direct message", "ok thanks"),
    ("Idan", "#general", "anyone up for lunch at 1?"),
  ]
  let asks = msgs.enumerated().map { i, m in
    Missions.Ask(n: i + 1, id: "\(i)", who: m.0, place: m.1, text: m.2, link: nil, at: Date())
  }
  Task { @MainActor in
    let t = Date()
    let cards = await Missions.cards(for: asks, me: "Gal")
    print(String(format: "%.1fs via %@", Date().timeIntervalSince(t), Assistant.current?.name ?? "no AI"))
    for c in cards { print("[\(c.icon.rawValue)] \(c.who): \(c.title) | \(c.line) | \(c.place)") }
    exit(0)
  }
  dispatchMain()
}

// `--thinkframes <png>` draws the thinking dots, frame after frame, side by side, four times their size.
if let i = CommandLine.arguments.firstIndex(of: "--thinkframes"), CommandLine.arguments.count > i + 1 {
  MainActor.assumeIsolated {
    let n = 8, w: CGFloat = 26 * 4, h: CGFloat = 16 * 4
    let strip = NSImage(size: NSSize(width: w * CGFloat(n + 1), height: h), flipped: false) { _ in
      NSColor(white: 0.16, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: w * CGFloat(n + 1), height: h).fill()
      AppDelegate.dots.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
      for k in 0..<n { AppDelegate.frame(Double(k) / Double(n)).draw(in: NSRect(x: w * CGFloat(k + 1), y: 0, width: w, height: h)) }
      return true
    }
    if let t = strip.tiffRepresentation, let r = NSBitmapImageRep(data: t), let png = r.representation(using: .png, properties: [:]) {
      try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    }
  }
  exit(0)
}

MainActor.assumeIsolated {
  // One copy only, however it was started. A second start just shows the first one's window.
  let me = NSRunningApplication.current
  let testing = CommandLine.arguments.count > 1
  if !testing, let id = me.bundleIdentifier,
     let twin = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me.processIdentifier }) {
    twin.activate()
    exit(0)
  }
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  // It starts as the dots in the menu bar only, and is a normal app while its window is open (syncPolicy). Checks run from the command line keep a normal app.
  app.setActivationPolicy(testing ? .regular : .accessory)
  app.run()
}
