// `Perch --mcp`: a small MCP server, so any agent can ask Perch about its own change before it says it is done.
// Perch hands it to every session it starts or picks up. Anyone can also add it to an agent by hand, for
// sessions started elsewhere. It reads git in the agent's folder and nothing else: no network, no GitHub.
import Foundation

enum PerchMCP {
  /// Answers MCP requests on standard input until it closes.
  static func serve() -> Never {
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
      case "tools/list": reply(id, ["tools": [tool]])
      case "tools/call":
        let args = params["arguments"] as? [String: Any] ?? [:]
        let folder = (args["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath
        let text = check(folder)
        reply(id, ["content": [["type": "text", "text": text]], "isError": false])
      default:
        send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "No method \(method)"]])
      }
    }
    exit(0)
  }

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

  /// The report for the change in a folder: everything since the branch left its base, saved or not.
  static func check(_ folder: String) -> String {
    let root = git(folder, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !root.isEmpty else { return "Not a git folder: \(folder)" }
    let base = base(root)
    let fork = git(root, ["merge-base", "HEAD", base]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !fork.isEmpty else { return "Could not find where this branch left \(base)." }
    let files = DiffFile.parse(git(root, ["diff", "--no-color", "--no-ext-diff", fork]))
    let loose = git(root, ["ls-files", "--others", "--exclude-standard"]).split(separator: "\n").count
    return report(files, base: base, loose: loose)
  }

  /// The branch a change is measured against: the remote's main branch, or origin/main when it names none.
  static func base(_ folder: String) -> String {
    let head = git(folder, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    return head.isEmpty ? "origin/main" : head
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
