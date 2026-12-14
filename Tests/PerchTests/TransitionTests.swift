import XCTest
@testable import Perch

final class TransitionTests: XCTestCase {
  @MainActor func testNavigationHasOneDestination() async {
    let nav = Nav()
    nav.opened = Opened(id: 1, tab: .files)
    nav.clash = 2
    XCTAssertNil(nav.opened)
    nav.opened = nil
    XCTAssertEqual(nav.clash, 2)
    nav.opened = Opened(id: 3)
    XCTAssertNil(nav.clash)
    nav.clash = nil
    XCTAssertEqual(nav.opened?.id, 3)
  }

  @MainActor func testViewerTransformsAndSingleRefresh() async {
    let viewer = ViewerModel()
    var draws = 0
    viewer.onChange = { draws += 1 }
    viewer.set(urls: ["first", "second"], index: 0, preview: nil)
    XCTAssertEqual(draws, 1)
    viewer.room = CGSize(width: 100, height: 80)
    viewer.fitted = viewer.room
    viewer.zoom(2, at: CGPoint(x: 10, y: -20))
    XCTAssertEqual(viewer.offset, CGSize(width: -10, height: 20))
    viewer.move(by: CGSize(width: 200, height: -200))
    XCTAssertEqual(viewer.held, CGSize(width: 50, height: -40))
    viewer.step(-1)
    XCTAssertEqual(viewer.index, 1)
    XCTAssertEqual(viewer.held, .zero)
    XCTAssertEqual(viewer.scale, 1)
    XCTAssertEqual(draws, 2)
  }

  @MainActor func testConflictPicksAreFrozenOutsideReady() async {
    let page = Clashes()
    let file = ClashFile.parse("file", "<<<<<<< ours\nleft\n=======\nright\n>>>>>>> theirs\n")
    XCTAssertEqual(file.hunks.count, 1)
    guard let hunk = file.hunks.first else { return }
    page.pick(file, hunk, .mine)
    XCTAssertTrue(page.picks.isEmpty)
    XCTAssertFalse(page.canPush)
  }

  @MainActor func testEditingTokenInvalidatesVerifiedAccount() async {
    let flow = SlackFlow(step: 2, who: SlackSetup.Who(name: "First", team: "Team", missing: []))
    XCTAssertEqual(flow.who?.name, "First")
    flow.token = "replacement"
    XCTAssertNil(flow.who)
    XCTAssertFalse(flow.checking)
  }

  @MainActor func testAgentStopIsTerminal() async {
    let run = AgentRun(kind: .codex, title: "Test", prID: nil, cwd: "/tmp")
    XCTAssertTrue(run.busy)
    run.stop()
    run.stop()
    XCTAssertEqual(run.state, .stopped)
    XCTAssertNil(run.ask)
    XCTAssertFalse(run.busy)
  }
}
