import XCTest
@testable import Perch

final class PullRequestTests: XCTestCase {
  func testViewedWritesSerializeAndRollbackToLastSuccess() {
    var mark = ViewedMark()
    XCTAssertTrue(mark.request(true))
    XCTAssertFalse(mark.request(false))
    XCTAssertEqual(mark.complete(true, success: true), .sendNext)
    XCTAssertEqual(mark.value, false)
    XCTAssertEqual(mark.complete(false, success: false), .failed)
    XCTAssertEqual(mark.value, true)
    XCTAssertTrue(mark.request(false))
    XCTAssertFalse(mark.request(true))
    XCTAssertFalse(mark.request(false))
    XCTAssertEqual(mark.complete(false, success: true), .done)
    XCTAssertEqual(mark.value, false)
  }

  func testOnlyTheLatestBlockingReviewCanBeRelayedAutomatically() {
    var pr = PR(id: 1, title: "", url: "", head: "", base: "", updatedAt: "", headOid: "", reviewDecision: "", failedChecks: "", isDraft: false, status: .blocked, note: "")
    pr.rounds = [Round(at: Date(), key: "new", status: .blocked, note: "")]
    XCTAssertTrue(pr.canAutoRelay("new", enabled: true))
    XCTAssertFalse(pr.canAutoRelay("new", enabled: false))
    XCTAssertFalse(pr.canAutoRelay("old", enabled: true))
    pr.status = .unreviewed
    XCTAssertFalse(pr.canAutoRelay("new", enabled: true))
  }

  func testSettingsResetInvalidatesEachFeedIndependently() throws {
    var reads = FeedReads()
    for feed in FeedReads.Feed.allCases {
      let old = try XCTUnwrap(reads.begin(feed))
      XCTAssertNil(reads.begin(feed))
      reads = FeedReads()
      let current = try XCTUnwrap(reads.begin(feed))
      XCTAssertFalse(reads.owns(old))
      reads.finish(old)
      XCTAssertTrue(reads.owns(current))
      reads.finish(current)
      XCTAssertFalse(reads.busy(feed))
    }
  }

  @MainActor func testDetailQueueLimitsPromotesAndCoalesces() async throws {
    let pages = Pages()
    for id in 1...5 { pages.enqueue(id, stamp: "A") }
    for id in 1...3 { XCTAssertEqual(pages.next()?.id, id) }
    XCTAssertNil(pages.next())
    pages.enqueue(5, stamp: "A", first: true, force: true)
    let urgent = try XCTUnwrap(pages.next())
    XCTAssertEqual(urgent.id, 5)
    XCTAssertTrue(urgent.force)
    pages.enqueue(5, stamp: "B")
    pages.enqueue(5, stamp: "C", first: true, force: true)
    XCTAssertFalse(pages.isLatest(urgent))
    XCTAssertNil(pages.next())
    pages.finish(urgent)
    let followUp = try XCTUnwrap(pages.next())
    XCTAssertTrue(pages.isLatest(followUp))
    XCTAssertEqual(followUp.stamp, "C")
    XCTAssertTrue(followUp.force)
    pages.reset()
    pages.enqueue(5, stamp: "C")
    let replacement = try XCTUnwrap(pages.next())
    pages.finish(followUp)
    XCTAssertFalse(pages.owns(followUp))
    XCTAssertTrue(pages.owns(replacement))
    pages.finish(replacement)
    XCTAssertTrue(pages.busy.isEmpty)
  }

  @MainActor func testOpeningSameRunningDetailDoesNotFetchTwice() async throws {
    let pages = Pages()
    pages.enqueue(1, stamp: "A")
    let first = try XCTUnwrap(pages.next())
    pages.enqueue(1, stamp: "A", first: true)
    XCTAssertTrue(pages.isLatest(first))
    pages.finish(first)
    XCTAssertNil(pages.next())
  }

  func testReviewCheckRejectsSupersededMessagesAndResets() throws {
    var checks = ReviewChecks()
    checks.update([1: "A", 2: "B", 3: "C", 4: "D"])
    let first = try XCTUnwrap(checks.next())
    XCTAssertNotNil(checks.next())
    XCTAssertNotNil(checks.next())
    XCTAssertNil(checks.next())
    checks.update([first.id: "new"])
    XCTAssertNil(checks.next())
    XCTAssertFalse(checks.accepts(first, message: first.key))
    checks.finish(first)
    let current = try XCTUnwrap(checks.next())
    XCTAssertFalse(checks.accepts(current, message: "later"))
    XCTAssertTrue(checks.accepts(current, message: "new"))
    checks = ReviewChecks()
    checks.update([first.id: "new"])
    let replacement = try XCTUnwrap(checks.next())
    checks.finish(current)
    XCTAssertFalse(checks.accepts(current, message: "new"))
    XCTAssertTrue(checks.accepts(replacement, message: "new"))
  }

  func testEditsDuringSubmissionRemainDrafts() {
    let original = Draft(path: "one", line: 1, side: "RIGHT", body: "before")
    let unchanged = Draft(path: "two", line: 2, side: "LEFT", body: "sent")
    var edited = original
    edited.body = "after"
    let new = Draft(path: "three", line: 3, side: "RIGHT", body: "new")
    let submission = ReviewSubmission(drafts: [original, unchanged], summary: "summary")
    XCTAssertEqual(submission.remaining(in: [edited, unchanged, new]), [edited, new])
    XCTAssertTrue(submission.remaining(in: [original, unchanged]).isEmpty)
  }

  func testSinceReviewUsesBothCommitsAndCachesEmptyDiff() {
    let range = SinceDiff.Range(base: "1", head: "2")
    let result = SinceDiff(range: range, state: .loaded([]))
    XCTAssertFalse(DrawnSource.since(range).allowsPrebuilt)
    XCTAssertTrue(DrawnSource.full("2").allowsPrebuilt)
    XCTAssertFalse(result.loading)
    XCTAssertTrue(result.files.isEmpty)
    XCTAssertNil(result.note)
    XCTAssertNotEqual(range, SinceDiff.Range(base: "0", head: "2"))
    XCTAssertNotEqual(range, SinceDiff.Range(base: "1", head: "3"))
  }
}
