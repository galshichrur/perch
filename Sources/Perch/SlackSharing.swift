import Foundation

struct SlackHistory {
  let folder: URL
  private var file: URL { folder.appendingPathComponent("slack-posts.json") }
  typealias Receipts = [String: [String: Date]]

  func read() throws -> Receipts {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
    return try JSONDecoder().decode(Receipts.self, from: Data(contentsOf: file))
  }

  static func locked<Value>(_ path: URL, operation: () async throws -> Value) async throws -> Value {
    let descriptor = open(path.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw SlackSetupError("Cannot open Perch’s Slack lock. Check folder permissions.") }
    defer { close(descriptor) }
    let deadline = ContinuousClock.now + .seconds(25)
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else { throw SlackSetupError("Another Slack request is busy. Try again shortly.") }
      try await Task.sleep(for: .milliseconds(100))
    }
    return try await operation()
  }

  func deliver(pull: String, head: String, channel: String, again: Bool, post: () async throws -> Void) async throws -> Bool {
    try await Self.locked(folder.appendingPathComponent("slack-posts.lock")) {
      var receipts = try read()
      let key = pull.lowercased() + "@" + head
      if !again, receipts[key]?[channel] != nil { return false }
      try Task.checkCancellation()
      try await post()
      receipts[key, default: [:]][channel] = Date()
      do { try JSONEncoder().encode(receipts).write(to: file, options: .atomic) }
      catch { throw SlackSetupError("Posted to Slack, but could not save the receipt. Do not resend.") }
      return true
    }
  }
}

extension Slack {
  enum Destination: Equatable { case name(String), id(String) }

  static func destination(_ input: String?, fallback: String?) -> Destination? {
    guard let raw = (input ?? fallback)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    if raw.range(of: #"^#[a-zA-Z0-9_-]{1,80}$"#, options: .regularExpression) != nil {
      return .name(String(raw.dropFirst()).lowercased())
    }
    var candidate = raw
    if let url = URL(string: raw), url.scheme == "https", url.host?.hasSuffix(".slack.com") == true {
      let path = url.pathComponents
      if path.count == 3, path[1] == "archives" { candidate = path[2] }
      if path.count == 4, path[1] == "client" { candidate = path[3] }
    }
    guard candidate.range(of: #"^[CG][A-Z0-9]{8,}$"#, options: .regularExpression) != nil else { return nil }
    return .id(candidate)
  }

  static func lookup(_ name: String, page: (String) async throws -> ([[String: Any]], String)) async throws -> String? {
    var cursor = ""
    var visited = Set<String>()
    while visited.insert(cursor).inserted {
      let (channels, next) = try await page(cursor)
      for channel in channels where channel["name"] as? String == name && channel["is_archived"] as? Bool != true && channel["is_private"] as? Bool != true {
        if let id = channel["id"] as? String, id.hasPrefix("C") { return id }
      }
      if next.isEmpty { break }
      cursor = next
    }
    return nil
  }

  static func pull(_ link: String) -> (owner: String, repo: String, number: Int)? {
    guard let url = URL(string: link), url.scheme == "https", url.host?.lowercased() == "github.com",
          url.user == nil, url.password == nil, url.port == nil else { return nil }
    let parts = url.pathComponents
    guard parts.count >= 5, parts[3] == "pull", let number = Int32(parts[4]), number > 0 else { return nil }
    return (parts[1], parts[2], Int(number))
  }

  static func share(link: String, channel: String?, again: Bool = false) async throws -> (posted: Bool, message: String) {
    guard let pull = pull(link) else { throw SlackSetupError("Provide a GitHub pull request URL, like https://github.com/owner/repo/pull/12.") }
    guard let target = destination(channel, fallback: UserDefaults.standard.string(forKey: "slackChannel")) else {
      throw SlackSetupError("Ask which Slack channel to use. Provide #channel or a Slack channel link. Nothing was posted.")
    }
    guard let token = Secret.get("slack-token"), !token.isEmpty else {
      throw SlackSetupError("Connect Slack in Perch → Settings → Connections first.")
    }
    let query = "query($o:String!,$n:String!,$num:Int!){repository(owner:$o,name:$n){pullRequest(number:$num){headRefOid state url}}}"
    guard let data = await GitHub.graphql(query, ["o": pull.owner, "n": pull.repo, "num": pull.number]),
          let pr = (data["repository"] as? [String: Any])?["pullRequest"] as? [String: Any],
          let head = pr["headRefOid"] as? String, !head.isEmpty, let url = pr["url"] as? String,
          Self.pull(url) != nil else { throw SlackSetupError("Could not verify the pull request. Check GitHub access.") }
    guard pr["state"] as? String == "OPEN" else { throw SlackSetupError("The pull request is not open. Nothing was posted.") }
    let id: String, label: String
    switch target {
    case .id(let value): id = value; label = value
    case .name(let name):
      guard let match = try await SlackRead.publicChannel(name, token: token) else {
        throw SlackSetupError("No active public channel named #\(name) in the connected workspace. Check the name or use a channel link.")
      }
      id = match; label = "#" + name
    }
    let posted = try await SlackHistory(folder: Config.supportDir).deliver(pull: url, head: head, channel: id, again: again) {
      if let error = await post(url, channel: id, token: token) { throw SlackSetupError(error) }
    }
    return (posted, posted ? "Sent #\(pull.number) to \(label) for review." : "Already sent #\(pull.number) to \(label) for this commit. Nothing new was posted.")
  }
}
