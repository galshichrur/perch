// How much each AI account on this Mac has left: Claude Code, Codex, Grok, Antigravity. Perch finds the ones you are
// logged in to and asks each provider the same question its own CLI asks. It reads your logins and, when a token has
// to be renewed, writes the new one back where the CLI keeps it, so the CLI stays logged in. It never logs in or out.
// The calls are the ones Claude Code, Codex, T3 Code and QuotaBar make.
import AppKit
import Foundation
import SwiftUI

enum Quota {
  typealias JSON = [String: Any]

  enum Provider: String, CaseIterable {
    case claude, codex, grok, antigravity
    var title: String { ["claude": "Claude", "codex": "Codex", "grok": "Grok", "antigravity": "Antigravity"][rawValue]! }
    var color: Color {
      switch self {
      case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
      case .codex: return Color(red: 0.25, green: 0.65, blue: 0.55)
      case .grok: return Color.primary
      case .antigravity: return Color(red: 0.30, green: 0.52, blue: 0.96)
      }
    }
    /// The mark's color: the maker's own where it has one, the text color where its mark is black and white.
    var ink: Color { self == .codex || self == .grok ? Color.primary : color }
    var mark: Mark {
      switch self {
      case .claude: return .claude
      case .codex: return .openai
      case .grok: return .grok
      case .antigravity: return .antigravity
      }
    }
  }

  /// One limit window: what is left of it, in percent, and when it fills up again.
  struct Window: Hashable, Codable {
    var label: String
    var left: Double
    var resets: Date?
  }

  struct Usage: Codable {
    var windows: [Window]
    var plan: String?
    /// The window that runs out first: the one that decides whether you can work now.
    var tightest: Window? { windows.min { $0.left < $1.left } }
  }

  struct Account: Identifiable {
    var provider: Provider
    var email: String?
    var id: String { provider.rawValue }
  }

  struct Failure: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
  }

  struct HTTPError: LocalizedError {
    let status: Int
    var errorDescription: String? { status == 429 ? "Asked too often, trying again soon" : "The provider said \(status)" }
  }

  static var home: String { NSHomeDirectory() }

  // MARK: Helpers

  static func readJSON(_ path: String) -> JSON? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? JSON
  }

  static func parse(_ s: String?) -> JSON? {
    guard let s, let d = s.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? JSON
  }

  static func num(_ v: Any?) -> Double? {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
  }

  /// ISO 8601 with any number of fractional digits (Claude and Grok send six).
  static func date(_ v: Any?) -> Date? {
    guard let s = v as? String, !s.isEmpty else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
  }

  static func clamp(_ v: Double) -> Double { min(100, max(0, v)) }

  static func jwt(_ token: String?) -> JSON? {
    guard let parts = token?.split(separator: "."), parts.count >= 2 else { return nil }
    var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b.count % 4 != 0 { b += "=" }
    guard let d = Data(base64Encoded: b) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? JSON
  }

  static func http(_ req: URLRequest) async throws -> JSON {
    var req = req
    req.timeoutInterval = 20
    let (data, resp) = try await URLSession.shared.data(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw HTTPError(status: status) }
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { throw Failure("Unexpected answer") }
    return obj
  }

  static func form(_ fields: [String: String]) -> Data {
    var c = URLComponents()
    c.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
    return Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
  }

  /// Writes through a temporary file and a rename, and keeps the file private.
  static func write(_ obj: JSON, to path: String) throws {
    let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])
    let url = URL(fileURLWithPath: path)
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    try data.write(to: tmp)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    if rename(tmp.path, url.path) != 0 {
      try? FileManager.default.removeItem(at: tmp)
      throw Failure("Could not save \(url.lastPathComponent)")
    }
  }

  /// Runs a tool and gives back what it printed. Its output goes to a file, not a pipe: a helper the tool leaves
  /// running (agy does) would hold a pipe open and the read would never end. Past the deadline the tool is stopped
  /// and the call fails, so a usage row can never wait forever.
  static func exec(_ path: String, _ args: [String], stdin: String? = nil, timeout: TimeInterval = 20, merge: Bool = false) async -> (out: String, ok: Bool) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("perch-usage-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
          let out = try? FileHandle(forWritingTo: file) else { return ("", false) }
    defer { try? FileManager.default.removeItem(at: file) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.currentDirectoryURL = URL(fileURLWithPath: home)
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + home + "/.local/bin"
    p.environment = env
    p.standardOutput = out
    p.standardError = merge ? out : FileHandle.nullDevice
    let inp = Pipe()
    p.standardInput = stdin == nil ? FileHandle.nullDevice : inp
    let finished: Bool = await withCheckedContinuation { cont in
      let once = OnceFlag()
      p.terminationHandler = { _ in if once.take() { cont.resume(returning: true) } }
      do { try p.run() } catch { if once.take() { cont.resume(returning: false) }; return }
      if let stdin {
        inp.fileHandleForWriting.write(Data(stdin.utf8))
        try? inp.fileHandleForWriting.close()
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
        if once.take() { if p.isRunning { p.terminate() }; cont.resume(returning: false) }
      }
    }
    try? out.close()
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    return (text, finished && p.terminationStatus == 0)
  }

  final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
  }

  /// The Keychain, through /usr/bin/security, which Claude Code's own item already trusts: no prompts.
  enum Keychain {
    static func read(_ service: String) async -> String? {
      let r = await exec("/usr/bin/security", ["find-generic-password", "-s", service, "-w"], timeout: 15)
      guard r.ok else { return nil }
      let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
      if s.hasPrefix("{") { return s }
      // `security -w` prints hex when the value holds bytes it cannot print.
      var bytes = [UInt8](); var i = s.startIndex
      while i < s.endIndex, let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex) {
        guard let b = UInt8(s[i..<j], radix: 16) else { return s }
        bytes.append(b); i = j
      }
      return String(bytes: bytes, encoding: .utf8) ?? s
    }

    static func write(_ service: String, _ value: String) async throws {
      let hex = Data(value.utf8).map { String(format: "%02x", $0) }.joined()
      // The secret goes in on stdin, never in the arguments, so `ps` never shows it.
      let cmd = "add-generic-password -U -a \"\(NSUserName())\" -s \"\(service)\" -X \(hex)\n"
      let r = await exec("/usr/bin/security", ["-i"], stdin: cmd, timeout: 15, merge: true)
      guard r.ok, !r.out.localizedCaseInsensitiveContains("error") else { throw Failure("Could not save the Claude login") }
    }
  }

  // MARK: Claude
  // GET api.anthropic.com/api/oauth/usage with the token Claude Code keeps in the Keychain.

  enum Claude {
    static let service = "Claude Code-credentials"
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    static func root() async -> JSON? { parse(await Keychain.read(service)) }
    static func login() async -> JSON? {
      guard let o = await root()?["claudeAiOauth"] as? JSON, o["accessToken"] is String else { return nil }
      return o
    }

    static func email() -> String? {
      ((readJSON(home + "/.claude.json")?["oauthAccount"] as? JSON)?["emailAddress"]) as? String
    }

    static func plan(_ o: JSON) -> String? {
      let tier = (o["rateLimitTier"] as? String ?? "").lowercased()
      if tier.contains("20x") { return "Max 20x" }
      if tier.contains("5x") { return "Max 5x" }
      guard let sub = o["subscriptionType"] as? String, !sub.isEmpty else { return nil }
      return sub.prefix(1).uppercased() + sub.dropFirst()
    }

    static func stale(_ o: JSON) -> Bool {
      guard let exp = num(o["expiresAt"]) else { return false }
      return exp / 1000 < Date().timeIntervalSince1970 + 120
    }

    /// Renews the token. The refresh token turns over, so the new pair goes back into Claude Code's own item,
    /// keeping everything else it holds, or the CLI would be logged out.
    static func renew(_ o: JSON) async throws -> JSON {
      // The CLI may have renewed it meanwhile: take theirs.
      if let live = await login(), live["accessToken"] as? String != o["accessToken"] as? String, !stale(live) { return live }
      guard let rt = o["refreshToken"] as? String else { throw Failure("Log in to Claude Code again") }
      var body: JSON = ["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID]
      if let scopes = o["scopes"] as? [String], !scopes.isEmpty { body["scope"] = scopes.joined(separator: " ") }
      var req = URLRequest(url: URL(string: "https://platform.claude.com/v1/oauth/token")!)
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
      let r: JSON
      do { r = try await http(req) } catch let e as HTTPError where e.status == 400 || e.status == 401 {
        throw Failure("Log in to Claude Code again")
      }
      guard let access = r["access_token"] as? String else { throw Failure("Could not renew the login") }
      var out = o
      out["accessToken"] = access
      if let nrt = r["refresh_token"] as? String { out["refreshToken"] = nrt }
      if let exp = num(r["expires_in"]) { out["expiresAt"] = Int64((Date().timeIntervalSince1970 + exp) * 1000) }
      var all = await root() ?? [:]
      all["claudeAiOauth"] = out
      guard let d = try? JSONSerialization.data(withJSONObject: all), let s = String(data: d, encoding: .utf8) else { throw Failure("Could not save the login") }
      try await Keychain.write(service, s)
      return out
    }

    static func fetch(_ token: String) async throws -> JSON {
      var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
      req.setValue("claude-code/2.1.273", forHTTPHeaderField: "User-Agent")
      return try await http(req)
    }

    static func windows(_ r: JSON) -> [Window] {
      func w(_ key: String, _ label: String) -> Window? {
        guard let x = r[key] as? JSON, let used = num(x["utilization_precise"]) ?? num(x["utilization"]) else { return nil }
        return Window(label: label, left: clamp(100 - used), resets: date(x["resets_at"]))
      }
      var out = [w("five_hour", "5 hours"), w("seven_day", "Week")].compactMap { $0 }
      if !out.contains(where: { $0.label == "Week" }),
         let l = (r["limits"] as? [JSON])?.first(where: { $0["kind"] as? String == "weekly_all" }),
         let used = num(l["percent_precise"]) ?? num(l["percent"]) {
        out.append(Window(label: "Week", left: clamp(100 - used), resets: date(l["resets_at"])))
      }
      if let opus = w("seven_day_opus", "Opus week") { out.append(opus) }
      return out
    }

    static func usage() async throws -> Usage {
      guard var o = await login() else { throw Failure("Log in to Claude Code") }
      if stale(o) { o = try await renew(o) }
      var r: JSON
      do { r = try await fetch(o["accessToken"] as? String ?? "") } catch let e as HTTPError where e.status == 401 {
        o = try await renew(o)
        r = try await fetch(o["accessToken"] as? String ?? "")
      }
      let ws = windows(r)
      guard !ws.isEmpty else { throw Failure("No limits in the answer") }
      return Usage(windows: ws, plan: plan(o))
    }
  }

  // MARK: Codex
  // GET chatgpt.com/backend-api/wham/usage with the token in ~/.codex/auth.json.

  enum Codex {
    static var path: String { home + "/.codex/auth.json" }
    static func tokens() -> JSON? {
      guard let t = readJSON(path)?["tokens"] as? JSON, t["access_token"] is String else { return nil }
      return t
    }
    static func email() -> String? { jwt(tokens()?["id_token"] as? String)?["email"] as? String }

    static func fetch(_ t: JSON) async throws -> JSON {
      var req = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
      req.setValue("Bearer \(t["access_token"] as? String ?? "")", forHTTPHeaderField: "Authorization")
      req.setValue("codex-1", forHTTPHeaderField: "OpenAI-Beta")
      req.setValue("Codex Desktop", forHTTPHeaderField: "Originator")
      if let a = t["account_id"] as? String { req.setValue(a, forHTTPHeaderField: "Chatgpt-Account-Id") }
      return try await http(req)
    }

    /// Renews and writes the new tokens back to ~/.codex/auth.json, so the CLI stays logged in.
    static func renew() async throws -> JSON {
      guard var file = readJSON(path), var t = file["tokens"] as? JSON, let rt = t["refresh_token"] as? String else {
        throw Failure("Run codex login")
      }
      var req = URLRequest(url: URL(string: "https://auth.openai.com/oauth/token")!)
      req.httpMethod = "POST"
      req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      req.httpBody = form(["grant_type": "refresh_token", "refresh_token": rt, "client_id": "app_EMoamEEZ73f0CkXaXp7hrann"])
      let r: JSON
      do { r = try await http(req) } catch is HTTPError { throw Failure("Run codex login") }
      for k in ["access_token", "refresh_token", "id_token"] { if let v = r[k] { t[k] = v } }
      file["tokens"] = t
      file["last_refresh"] = ISO8601DateFormatter().string(from: Date())
      try write(file, to: path)
      return t
    }

    static func usage() async throws -> Usage {
      guard var t = tokens() else { throw Failure("Run codex login") }
      var r: JSON
      do { r = try await fetch(t) } catch let e as HTTPError where e.status == 401 {
        t = try await renew()
        r = try await fetch(t)
      }
      let rl = r["rate_limit"] as? JSON
      let ws: [Window] = [rl?["primary_window"], rl?["secondary_window"]].compactMap { $0 as? JSON }.map { w in
        let secs = num(w["limit_window_seconds"]) ?? 0
        let label = secs >= 5 * 86400 ? "Week" : secs > 0 ? "\(Int(secs / 3600)) hours" : "Limit"
        let reset = num(w["reset_at"]).map { Date(timeIntervalSince1970: $0) } ?? num(w["reset_after_seconds"]).map { Date().addingTimeInterval($0) }
        return Window(label: label, left: clamp(100 - (num(w["used_percent"]) ?? 0)), resets: reset)
      }
      guard !ws.isEmpty else { throw Failure("No limits in the answer") }
      let raw = (r["plan_type"] as? String ?? "").lowercased()
      let plan = ["prolite": "Pro", "pro": "Pro", "plus": "Plus", "team": "Team", "business": "Business"][raw] ?? (raw.isEmpty ? nil : raw.capitalized)
      return Usage(windows: ws, plan: plan)
    }
  }

  // MARK: Grok
  // GET cli-chat-proxy.grok.com/v1/billing with the Grok CLI's token from ~/.grok/auth.json.

  enum Grok {
    static var path: String { home + "/.grok/auth.json" }
    static func entry() -> (key: String, value: JSON)? {
      guard let f = readJSON(path), let k = f.keys.sorted().first(where: { (f[$0] as? JSON)?["key"] is String }) else { return nil }
      return (k, f[k] as! JSON)
    }
    static func email() -> String? { entry()?.value["email"] as? String }

    static func fetch(_ e: JSON) async throws -> JSON {
      var req = URLRequest(url: URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!)
      req.setValue("Bearer \(e["key"] as? String ?? "")", forHTTPHeaderField: "Authorization")
      req.setValue("xai-grok-cli", forHTTPHeaderField: "x-xai-token-auth")
      req.setValue("1.0.104", forHTTPHeaderField: "x-grok-client-version")
      req.setValue("grok-cli/1.0.104", forHTTPHeaderField: "User-Agent")
      return try await http(req)
    }

    static func renew() async throws -> JSON {
      guard var file = readJSON(path), let (k, cur) = entry(), let rt = cur["refresh_token"] as? String else { throw Failure("Run grok login") }
      var e = cur
      let issuer = e["oidc_issuer"] as? String ?? "https://auth.x.ai"
      var req = URLRequest(url: URL(string: issuer + "/oauth2/token")!)
      req.httpMethod = "POST"
      req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      req.httpBody = form(["grant_type": "refresh_token", "refresh_token": rt, "client_id": e["oidc_client_id"] as? String ?? ""])
      let r: JSON
      do { r = try await http(req) } catch is HTTPError { throw Failure("Run grok login") }
      guard let access = r["access_token"] as? String else { throw Failure("Could not renew the login") }
      e["key"] = access
      if let nrt = r["refresh_token"] as? String { e["refresh_token"] = nrt }
      if let exp = num(r["expires_in"]) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS'Z'"
        e["expires_at"] = f.string(from: Date().addingTimeInterval(exp))
      }
      file[k] = e
      try write(file, to: path)
      return e
    }

    static func usage() async throws -> Usage {
      guard var e = entry()?.value else { throw Failure("Run grok login") }
      if let exp = date(e["expires_at"]), exp < Date().addingTimeInterval(120) { e = try await renew() }
      var r: JSON
      do { r = try await fetch(e) } catch let err as HTTPError where err.status == 401 || err.status == 403 {
        e = try await renew()
        r = try await fetch(e)
      }
      let cfg = r["config"] as? JSON
      let period = cfg?["currentPeriod"] as? JSON
      let monthly = (period?["type"] as? String ?? "").hasSuffix("MONTHLY")
      return Usage(windows: [Window(label: monthly ? "Month" : "Week", left: clamp(100 - (num(cfg?["creditUsagePercent"]) ?? 0)),
                                    resets: date(period?["end"] ?? cfg?["billingPeriodEnd"]))])
    }
  }

  // MARK: Antigravity
  // `agy usage --json`, the same command T3 Code runs.

  enum Antigravity {
    static var cli: String? { let p = Tools.find("agy"); return Tools.has(p) ? p : nil }

    static func usage() async throws -> Usage {
      guard let agy = cli else { throw Failure("Antigravity is not installed") }
      let r = await exec(agy, ["usage", "--json"], timeout: 30, merge: true)
      if r.out.localizedCaseInsensitiveContains("sign in") { throw Failure("Sign in to Antigravity") }
      // The JSON is the last thing printed; anything before it is a notice.
      let text = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
      let json = parse(text) ?? text.range(of: "{").flatMap { parse(String(text[$0.lowerBound...])) }
      guard let json, json["status"] as? String == "SUCCESS" else { throw Failure("agy usage failed") }
      let groups = ((json["command"] as? JSON)?["data"] as? JSON)?["groups"] as? [JSON] ?? []
      var ws: [Window] = []
      for g in groups {
        let group = (g["name"] as? String ?? "").replacingOccurrences(of: " Models", with: "")
        for b in g["buckets"] as? [JSON] ?? [] {
          guard let frac = num(b["remaining_fraction"]) else { continue }
          let span = b["window"] as? String == "5h" ? "5 hours" : "Week"
          ws.append(Window(label: groups.count > 1 ? "\(group), \(span.lowercased())" : span, left: clamp(frac * 100), resets: date(b["reset_time"])))
        }
      }
      guard !ws.isEmpty else { throw Failure("No limits in agy usage") }
      return Usage(windows: ws, plan: groups.count == 1 ? groups[0]["name"] as? String : nil)
    }
  }

  // MARK: What is on this Mac

  static func accounts() async -> [Account] {
    var out: [Account] = []
    if await Claude.login() != nil { out.append(Account(provider: .claude, email: Claude.email())) }
    if Codex.tokens() != nil { out.append(Account(provider: .codex, email: Codex.email())) }
    if Grok.entry() != nil { out.append(Account(provider: .grok, email: Grok.email())) }
    if Antigravity.cli != nil { out.append(Account(provider: .antigravity, email: nil)) }
    return out
  }

  /// Every step has its own deadline (a tool 15 to 30 seconds, a request 20), so this always ends.
  /// No wrapper with a deadline of its own around it.
  static func usage(_ p: Provider) async throws -> Usage {
    switch p {
    case .claude: return try await Claude.usage()
    case .codex: return try await Codex.usage()
    case .grok: return try await Grok.usage()
    case .antigravity: return try await Antigravity.usage()
    }
  }

  /// "in 3h 12m", "in 2d 4h", "now".
  static func until(_ d: Date?, now: Date = Date()) -> String? {
    guard let d else { return nil }
    let s = d.timeIntervalSince(now)
    if s <= 0 { return "now" }
    let m = Int(s / 60), h = m / 60, days = h / 24
    if days > 0 { return "in \(days)d \(h % 24)h" }
    if h > 0 { return "in \(h)h \(m % 60)m" }
    return "in \(max(1, m))m"
  }
}

/// The accounts and what each has left. It looks again every five minutes, and when you come back to Perch
/// after a minute away.
@MainActor
final class UsageStore: ObservableObject {
  static let shared = UsageStore()

  enum State {
    case loading
    case ok(Quota.Usage)
    case failed(String, last: Quota.Usage?)
    var usage: Quota.Usage? {
      switch self {
      case .ok(let u): return u
      case .failed(_, let u): return u
      case .loading: return nil
      }
    }
  }

  @Published private(set) var accounts: [Quota.Account] = []
  @Published private(set) var states: [String: State] = [:]
  @Published private(set) var updated: Date?
  private var busy = false
  /// A provider that said "too often" is left alone until then.
  private var restUntil: [String: Date] = [:]
  /// The last numbers each provider gave, kept so a restart, or a provider that is busy, still shows them.
  private static let saved = Config.supportDir.appendingPathComponent("usage.json")
  private var timer: Timer?

  private init() {
    if demo { fill(); return }
    if let d = try? Data(contentsOf: Self.saved), let last = try? JSONDecoder().decode([String: Quota.Usage].self, from: d) {
      for (id, u) in last { states[id] = .ok(u) }
    }
    timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in Task { @MainActor in await UsageStore.shared.load() } }
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      Task { @MainActor in
        let s = UsageStore.shared
        if let u = s.updated, Date().timeIntervalSince(u) < 60 { return }
        await s.load()
      }
    }
    Task { await load() }
  }

  func load() async {
    guard !busy, !demo else { return }
    busy = true
    defer { busy = false }
    let found = await Quota.accounts()
    accounts = found
    for a in found where states[a.id] == nil { states[a.id] = .loading }
    // One plain task per account, all at once. Each hands back only plain values (the numbers, or the words to
    // show and whether to rest), and the account is taken from this side, never carried back through the task.
    let now = Date()
    let ask = found.filter { (restUntil[$0.id] ?? .distantPast) <= now }
    let runs = ask.map { a in Task.detached { await Self.fetch(a.provider) } }
    for (a, t) in zip(ask, runs) {
      let r = await t.value
      if let u = r.usage { states[a.id] = .ok(u); continue }
      if r.rest { restUntil[a.id] = Date().addingTimeInterval(300) }
      let last = states[a.id]?.usage
      states[a.id] = .failed(r.message, last: last)
    }
    var keep: [String: Quota.Usage] = [:]
    for a in found { if let u = states[a.id]?.usage { keep[a.id] = u } }
    if let d = try? JSONEncoder().encode(keep) { try? d.write(to: Self.saved, options: .atomic) }
    updated = Date()
  }

  struct Fetched: Sendable {
    var usage: Quota.Usage?
    var message = ""
    var rest = false
  }

  nonisolated private static func fetch(_ p: Quota.Provider) async -> Fetched {
    do { return Fetched(usage: try await Quota.usage(p)) } catch {
      return Fetched(usage: nil, message: say(error), rest: (error as? Quota.HTTPError)?.status == 429)
    }
  }

  nonisolated private static func say(_ e: Error) -> String {
    if let u = e as? URLError { return u.code == .notConnectedToInternet ? "Offline" : "Could not reach the provider" }
    return e.localizedDescription
  }

  /// The demo's accounts.
  private func fill() {
    let now = Date()
    accounts = [.claude, .codex, .grok, .antigravity].map { Quota.Account(provider: $0, email: $0 == .antigravity ? nil : "you@acme.dev") }
    states = [
      "claude": .ok(Quota.Usage(windows: [Quota.Window(label: "5 hours", left: 72, resets: now.addingTimeInterval(9_000)),
                                          Quota.Window(label: "Week", left: 41, resets: now.addingTimeInterval(260_000))], plan: "Max 5x")),
      "codex": .ok(Quota.Usage(windows: [Quota.Window(label: "5 hours", left: 94, resets: now.addingTimeInterval(14_000)),
                                         Quota.Window(label: "Week", left: 18, resets: now.addingTimeInterval(90_000))], plan: "Pro")),
      "grok": .ok(Quota.Usage(windows: [Quota.Window(label: "Week", left: 63, resets: now.addingTimeInterval(70_000))], plan: nil)),
      "antigravity": .ok(Quota.Usage(windows: [Quota.Window(label: "Week", left: 8, resets: now.addingTimeInterval(330_000))], plan: nil)),
    ]
    updated = now
  }
}
