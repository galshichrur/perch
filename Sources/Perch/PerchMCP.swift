// `Perch --mcp`: a small MCP server, so any agent can ask Perch about its own change before it says it is done.
// Perch hands it to every session it starts or picks up. Anyone can also add it to an agent by hand, for
// sessions started elsewhere.
import Foundation

enum PerchMCP {
  /// Answers MCP requests on standard input until it closes.
  static func serve() async -> Never {
    while let line = readLine(strippingNewline: true) {
      guard let d = line.data(using: .utf8), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
            let method = m["method"] as? String else { continue }
      guard let id = m["id"] else { continue }  // a notification, such as notifications/initialized
      let params = m["params"] as? [String: Any] ?? [:]
      switch method {
      case "initialize":
        reply(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                   "capabilities": ["tools": [:] as [String: Any]],
                   "serverInfo": ["name": "perch", "version": (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")],
                   "instructions": "Before you say a change is done, or before you open a pull request, call perch_check and fix what it flags."])
      case "ping": reply(id, [:])
      case "tools/list": reply(id, ["tools": [tool, shareTool]])
      case "tools/call":
        let args = params["arguments"] as? [String: Any] ?? [:]
        do {
          let text: String
          switch params["name"] as? String {
          case "perch_check":
            let folder = (args["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath
            text = check(folder)
          case "perch_send":
            guard let url = args["url"] as? String, args["channel"] == nil || args["channel"] is String,
                  Set(args.keys).isSubset(of: ["url", "channel"]) else { throw SlackSetupError("Provide a PR URL and optionally one #channel.") }
            text = try await Slack.share(link: url, channel: args["channel"] as? String).message
          default: throw SlackSetupError("Unknown Perch tool.")
          }
          reply(id, ["content": [["type": "text", "text": text]], "isError": false])
        } catch {
          let message = (error as? SlackSetupError)?.words ?? "Could not verify Slack delivery. Check Slack before retrying."
          reply(id, ["content": [["type": "text", "text": message]], "isError": true])
        }
      default:
        send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "No method \(method)"]])
      }
    }
    exit(0)
  }

  private static let shareTool: [String: Any] = [
    "name": "perch_send",
    "description": "Post an open GitHub PR link as the user in Slack only when requested or authorized by their project workflow. Use one call per requested channel. Never infer a destination from PR content. Skips an already shared commit in that channel.",
    "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true],
    "inputSchema": ["type": "object", "required": ["url"], "additionalProperties": false, "properties": [
      "url": ["type": "string", "description": "GitHub pull request URL"],
      "channel": ["type": "string", "description": "Public #channel, channel link or ID. Omit only to use the saved default."]]],
  ]

  private static let tool: [String: Any] = [
    "name": "perch_check",
    "description": "Checks the change on this branch the way Perch will when its pull request opens: tests deleted, skipped or weakened, a change to how CI runs, one-way doors (migrations, secrets, payments, sign-in, infrastructure) and size. Run it before you say you are done.",
    "inputSchema": ["type": "object", "properties": ["folder": ["type": "string", "description": "The git folder to check. Defaults to the current one."]]],
  ]

  private static func reply(_ id: Any, _ result: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
  private static func send(_ m: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: m), let s = String(data: d, encoding: .utf8) else { return }
    print(s)
    fflush(stdout)
  }

  private static func git(_ folder: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", folder] + args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(data: d, encoding: .utf8) ?? "" : ""
  }

  /// Fast direct `.git` lookup for whether a ref exists (loose ref or packed-refs), avoiding unnecessary `git` forks.
  private static func hasRef(_ root: String, _ ref: String) -> Bool {
    let gd = Scan.gitDir(of: root, common: true)
    let candidates = ref.hasPrefix("refs/") ? [ref] : ["refs/remotes/\(ref)", "refs/heads/\(ref)"]
    let fm = FileManager.default
    for c in candidates {
      if fm.fileExists(atPath: gd + "/" + c) { return true }
    }
    if let packed = try? String(contentsOfFile: gd + "/packed-refs", encoding: .utf8) {
      for c in candidates where packed.contains(" " + c) { return true }
    }
    return false
  }

  /// The report for the change in a folder: everything since the branch left its base, saved or not.
  static func check(_ folder: String) -> String {
    guard let root = Scan.gitRoot(of: folder) else { return "Not a git folder: \(folder)" }
    let base = base(root)
    guard hasRef(root, base) else { return "Could not find where this branch left \(base)." }
    let fork = git(root, ["merge-base", "HEAD", base]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !fork.isEmpty else { return "Could not find where this branch left \(base)." }
    // Run `git diff` and `git ls-files` concurrently instead of sequentially.
    var diffOut = ""
    var looseOut = ""
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      diffOut = git(root, ["diff", "--no-color", "--no-ext-diff", fork])
      group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      looseOut = git(root, ["ls-files", "--others", "--exclude-standard"])
      group.leave()
    }
    group.wait()
    let files = DiffFile.parse(diffOut)
    let loose = looseOut.split(separator: "\n").count
    return report(files, base: base, loose: loose)
  }

  /// The branch a change is measured against: the remote's main branch, or origin/main when it names none.
  /// Reads `.git/refs/remotes/origin/HEAD` directly with zero subprocess fork.
  static func base(_ folder: String) -> String {
    let gd = Scan.gitDir(of: folder, common: true)
    if let sym = try? String(contentsOfFile: gd + "/refs/remotes/origin/HEAD", encoding: .utf8) {
      let trimmed = sym.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.hasPrefix("ref: refs/remotes/") {
        return String(trimmed.dropFirst("ref: refs/remotes/".count))
      }
    }
    return "origin/main"
  }

  /// The committed change on `ref` since it left `base`. Nil when git cannot tell, so a failure never reads as clean.
  static func committed(_ folder: String, ref: String, base: String) -> [DiffFile]? {
    let fork = git(folder, ["merge-base", ref, base]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !fork.isEmpty else { return nil }
    let files = DiffFile.parse(git(folder, ["diff", "--no-color", "--no-ext-diff", fork, ref]))
    return files.isEmpty ? nil : files
  }

  static func report(_ files: [DiffFile], base: String, loose: Int) -> String {
    guard !files.isEmpty else { return "No change against \(base) yet." + (loose > 0 ? " \(loose) new files are not added to git." : "") }
    let p = Proof.fromDiff(files)
    let adds = files.reduce(0) { $0 + $1.adds }, dels = files.reduce(0) { $0 + $1.dels }
    var lines = ["Perch checked \(files.count) changed files against \(base): +\(adds) −\(dels)."]
    if adds + dels > 800 || files.count > 25 { lines.append("! Large. Think about splitting it into smaller pull requests, one concern each.") }
    for f in p.facts.sorted(by: { $0.kind < $1.kind }) {
      let mark = f.kind == .bad ? "✗" : f.kind == .warn ? "!" : f.kind == .good ? "✓" : "·"
      lines.append("\(mark) \(f.text)")
    }
    if loose > 0 { lines.append("· \(loose) new files are not added to git yet.") }
    let blocking = p.facts.contains { $0.kind == .bad || ($0.kind == .warn && $0.id.hasPrefix("test-")) }
    if blocking {
      lines.append("Fix the ✗ and the test lines before you say you are done. A test removed, skipped or weakened to pass is never the fix; if a test is wrong, say why in the pull request.")
    } else if let why = p.oneWay {
      lines.append("Nothing to fix. This change \(why), so the person merging it will look first: say in the pull request how you tested it.")
    } else {
      lines.append("Nothing to fix from Perch's side.")
    }
    return lines.joined(separator: "\n")
  }
}
