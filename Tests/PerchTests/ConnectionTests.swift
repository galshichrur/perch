import XCTest
@testable import Perch

final class ConnectionTests: XCTestCase {
  func testLateUnauthorizedResponseCannotReplaceCurrentAccount() async {
    let cache = GitHubAuth()
    _ = await cache.token(fresh: false) { "previous" }
    _ = await cache.token(fresh: true) { "new" }
    let retry = await cache.token(fresh: false, rejected: "previous") { XCTFail("replaced new credentials"); return "" }
    XCTAssertEqual(retry, "new")
    let updated = await cache.token(fresh: false, rejected: "new") { "updated" }
    XCTAssertEqual(updated, "updated")
  }

  func testBackgroundReadCannotUndoANewerProbeOrManualChange() {
    var read = LatestRead()
    let first = read.begin()
    let second = read.begin()
    XCTAssertFalse(read.owns(first))
    XCTAssertTrue(read.owns(second))
    read.invalidate()
    XCTAssertFalse(read.owns(second))
  }

  @MainActor func testYearRefreshRetainsCacheButRetryClearsError() async {
    let cached = Wrapped.demoStats()
    let refresh = Wrapped.State.loading(cached)
    XCTAssertTrue(refresh.loading)
    XCTAssertEqual(refresh.stats?.count, cached.count)
    XCTAssertNotNil(Wrapped.State.failed.failed)
    XCTAssertNil(Wrapped.State.loading(nil).failed)
    XCTAssertFalse(Wrapped.State.ready(cached).loading)
  }

  @MainActor func testCancelledMissionPollCannotRestoreAccountOrError() async {
    let missions = Missions()
    for fail in [false, true] {
      let poll = Task {
        await missions.poll(token: "fixture") { _ in
          withUnsafeCurrentTask { $0?.cancel() }
          if fail { throw SlackRead.Failure.slack("invalid_auth") }
          return SlackRead.Me(id: "u", team: "t", teamURL: "", name: "old", teamName: "team", scopes: [])
        }
      }
      _ = await poll.value
      XCTAssertEqual(missions.state, .off)
      XCTAssertTrue(missions.whoAmI.isEmpty)
    }
  }

  func testAccountRefreshSupersedesPendingLookup() async {
    let cache = GitHubAuth()
    let started = expectation(description: "first lookup started")
    let (stream, release) = AsyncStream<Void>.makeStream()
    let old = Task {
      await cache.token(fresh: false) {
        started.fulfill()
        for await _ in stream { break }
        return "previous"
      }
    }
    await fulfillment(of: [started], timeout: 2)
    let current = await cache.token(fresh: true) { "current" }
    release.finish()
    let previous = await old.value
    let cached = await cache.token(fresh: false) { XCTFail("lost cached token"); return "" }
    XCTAssertEqual(current, "current")
    XCTAssertEqual(previous, "")
    XCTAssertEqual(cached, "current")
  }

  @MainActor func testOnlyCurrentCheckCanVerifyAToken() async throws {
    let flow = SlackFlow(step: 2)
    flow.token = "  first  "
    let first = try XCTUnwrap(flow.beginCheck())
    XCTAssertEqual(first.token, "first")
    XCTAssertNil(flow.beginCheck())
    flow.token = "second"
    flow.token = "first"
    let current = try XCTUnwrap(flow.beginCheck())
    let user = SlackSetup.Who(name: "Test", team: "Team", missing: [])
    XCTAssertFalse(flow.complete(first, .success(user)))
    XCTAssertTrue(flow.checking)
    XCTAssertNil(flow.verifiedToken)
    XCTAssertTrue(flow.complete(current, .failure(SlackSetupError("try again"))))
    XCTAssertEqual(flow.problem, "try again")
    let retry = try XCTUnwrap(flow.beginCheck())
    XCTAssertTrue(flow.complete(retry, .success(user)))
    XCTAssertEqual(flow.verifiedToken, "first")
    XCTAssertTrue(flow.problem.isEmpty)
    flow.token = "  "
    XCTAssertNil(flow.verifiedToken)
    XCTAssertNil(flow.beginCheck())
  }

  func testSignInRejectsOldProcessEvents() {
    let first = Process(), next = Process()
    var phase = Onboard.SignIn.requesting(first)
    phase.receive("ABCD-1234", from: first)
    XCTAssertEqual(phase.code, "ABCD-1234")
    phase = .requesting(next)
    phase.receive("ABCD-1234", from: first)
    XCTAssertTrue(phase.code.isEmpty)
    XCTAssertFalse(phase.owns(first))
    XCTAssertTrue(phase.owns(next))
    phase = .finishing(next)
    phase.receive("LATE-1234", from: next)
    XCTAssertTrue(phase.code.isEmpty)
    phase = .idle
    XCTAssertFalse(phase.owns(next))
  }
}
