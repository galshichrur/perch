import XCTest
@testable import Perch

final class SlackSharingTests: XCTestCase {
  func testConcurrentRequestsOnlyPostOnce() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let results = try await withThrowingTaskGroup(of: Bool.self) { group in
      for _ in 0..<3 {
        group.addTask {
          try await SlackHistory(folder: folder).deliver(pull: "repo#1", head: "first", channel: "a", again: false) {
            try await Task.sleep(for: .milliseconds(20))
          }
        }
      }
      return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    XCTAssertEqual(results, 1)
  }

  func testExplicitChannelNeverFallsBack() {
    XCTAssertEqual(Slack.destination(nil, fallback: "#general"), .name("general"))
    XCTAssertEqual(Slack.destination("#Cabinet-Dev", fallback: "#general"), .name("cabinet-dev"))
    XCTAssertNil(Slack.destination("", fallback: "#general"))
    XCTAssertNil(Slack.destination("#foo #bar", fallback: "#general"))
    XCTAssertNil(Slack.destination(nil, fallback: nil))
    XCTAssertNil(Slack.destination("https://example.com/C12345678", fallback: nil))
    XCTAssertNil(Slack.destination("D12345678", fallback: nil))
    XCTAssertEqual(Slack.destination("https://acme.slack.com/archives/C12345678", fallback: nil), .id("C12345678"))
  }

  func testPublicLookupFollowsEmptyPagesAndRequiresAnExactName() async throws {
    var pages = ["", "next", "last"]
    let channel = try await Slack.lookup("dev") { cursor in
      XCTAssertEqual(cursor, pages.removeFirst())
      switch cursor {
      case "": return ([], "next")
      case "next": return ([["name": "dev-old", "id": "C11111111"], ["name": "dev", "id": "C22222222", "is_archived": true]], "last")
      default: return ([["name": "dev", "id": "C33333333"]], "")
      }
    }
    XCTAssertEqual(channel, "C33333333")
    let missing = try await Slack.lookup("dev") { _ in ([["name": "dev", "id": "C44444444", "is_private": true]], "") }
    XCTAssertNil(missing)
  }

  func testOnlyGitHubPullRequestLinksAreAccepted() {
    XCTAssertNotNil(Slack.pull("https://github.com/acme/demo/pull/23/files#diff-123"))
    for link in ["https://notgithub.com/acme/demo/pull/23", "https://github.com/acme/demo/pull/23text", "https://github.com/acme/demo/issues/23", "https://github.com/acme/demo/pull/0"] {
      XCTAssertNil(Slack.pull(link))
    }
  }

  func testDeliveryIsScopedToPullCommitAndChannelAndOnlyRecordsSuccess() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let history = SlackHistory(folder: folder)
    var posts = 0
    func send(_ channel: String, _ head: String, pull: String = "acme/repo#2", fail: Bool = false) async throws {
      _ = try await history.deliver(pull: pull, head: head, channel: channel, again: false) {
        posts += 1
        if fail { throw SlackSetupError("failed") }
      }
    }
    do { try await send("a", "first", fail: true); XCTFail() } catch is SlackSetupError {}
    try await send("a", "first")
    try await send("b", "first")
    try await send("a", "first")
    XCTAssertEqual(posts, 3)
    try await send("a", "second")
    try await send("a", "second", pull: "acme/other#2")
    XCTAssertEqual(posts, 5)
  }
}
