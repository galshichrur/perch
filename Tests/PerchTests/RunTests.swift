import XCTest
@testable import Perch

final class RunTests: XCTestCase {
  @MainActor func testPermissionsAreFIFOAndExactlyOnce() async throws {
    let run = AgentRun(kind: .codex, title: "Test", prID: nil, cwd: "/tmp")
    var replies: [String?] = []
    run.asked([:]) { replies.append($0) }
    let original = try XCTUnwrap(run.ask)
    run.asked([:]) { replies.append($0) }
    XCTAssertEqual(run.ask?.id, original.id)
    original.answer("selected")
    let second = try XCTUnwrap(run.ask)
    original.answer("duplicate")
    XCTAssertEqual(run.ask?.id, second.id)
    run.asked([:]) { replies.append($0) }
    run.stop()
    second.answer("stale")
    run.asked([:]) { replies.append($0) }
    XCTAssertNil(run.ask)
    XCTAssertEqual(replies, ["selected", nil, nil, nil])
  }

  func testClosedTransportRejectsEvenUnboundedCalls() async {
    let connection = ACPConn(kind: .codex, path: "/usr/bin/false", args: [], cwd: "/tmp")
    connection.close()
    connection.close()
    let replied = expectation(description: "closed connection rejected the call")
    Task {
      let result = await connection.call("test", [:], timeout: 0)
      XCTAssertNil(result)
      replied.fulfill()
    }
    await fulfillment(of: [replied], timeout: 2)
  }

  func testJobExitIdentityAndGracePeriod() {
    let now = Date(timeIntervalSince1970: 100)
    let previous = Job(option: "web", name: "Web", since: now, before: [12])
    var job = Job(option: "web", name: "Web", since: now, before: [12])
    XCTAssertFalse(job.exited(previous.id, code: 1, at: now))
    XCTAssertEqual(job.outcome(listeners: [12], at: now), .waiting)
    XCTAssertTrue(job.exited(job.id, code: 0, at: now))
    XCTAssertFalse(job.exited(job.id, code: 1, at: now))
    XCTAssertEqual(job.outcome(listeners: [12], at: now.addingTimeInterval(6)), .waiting)
    XCTAssertEqual(job.outcome(listeners: [], at: now.addingTimeInterval(6.01)), .up)
    var failed = previous
    XCTAssertTrue(failed.exited(previous.id, code: 1, at: now))
    XCTAssertEqual(failed.outcome(listeners: [12], at: now), .failed)
    XCTAssertEqual(failed.outcome(listeners: [12, 13], at: now), .up)
  }
}
