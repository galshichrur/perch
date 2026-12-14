import XCTest
@testable import Perch

final class NotificationTests: XCTestCase {
  private func request(_ id: Int, _ ask: Ask, head: String = "first") -> PR {
    var pr = PR(id: id, title: "", url: "", head: "", base: "", updatedAt: "", headOid: head, reviewDecision: "", failedChecks: "", isDraft: false, status: .unreviewed, note: "")
    pr.ask = ask
    return pr
  }

  func testPushesAndTemporarySearchGapsDoNotReplayReviewAlerts() {
    var news = ReviewNews()
    XCTAssertTrue(news.update([request(951, .back)]).isEmpty)
    XCTAssertTrue(news.update([request(951, .back, head: "second")]).isEmpty)
    XCTAssertTrue(news.update([]).isEmpty)
    XCTAssertTrue(news.update([request(951, .back, head: "third")]).isEmpty)
    XCTAssertTrue(news.update([request(951, .waiting)]).isEmpty)
    XCTAssertEqual(news.update([request(951, .back)]).map(\.id), [951])
    XCTAssertTrue(news.update([request(951, .back)]).isEmpty)
  }

  func testSleepDoesNotReplayAlertsButLongRemovedRequestsCanReturn() {
    var news = ReviewNews()
    let start = Date()
    let pending = request(951, .back)
    XCTAssertTrue(news.update([pending], at: start).isEmpty)
    XCTAssertTrue(news.update([pending], at: start.addingTimeInterval(90000)).isEmpty)
    XCTAssertTrue(news.update([], at: start.addingTimeInterval(180000)).isEmpty)
    XCTAssertEqual(news.update([pending], at: start.addingTimeInterval(180001)).map(\.id), [951])
  }

  @MainActor func testBatchHasOneAlertButKeepsBothUnreadIDs() async throws {
    var news = ReviewNews()
    XCTAssertTrue(news.update([]).isEmpty)
    let requests = news.update([request(951, .back), request(687, .new)])
    XCTAssertEqual(requests.map(\.id), [951, 687])
    let batch = try XCTUnwrap(Herald.Notice.reviews(requests, thumbnails: [:]))
    XCTAssertTrue(batch.opensReviews)
    XCTAssertEqual(batch.words, "2 reviews")
    XCTAssertNil(Herald.Notice.reviews([], thumbnails: [:]))
    let single = try XCTUnwrap(Herald.Notice.reviews([try XCTUnwrap(requests.first)], thumbnails: [:]))
    XCTAssertFalse(single.opensReviews)
    XCTAssertEqual(single.id, 951)
    XCTAssertEqual(single.icon, Ask.back.icon)
  }

  func testFadeOwnsSlotUntilCloseAndIgnoresStaleCallbacks() {
    var slot = Herald.Presentation<NSObject>.idle
    let first = NSObject(), second = NSObject()
    XCTAssertTrue(slot.show(first))
    XCTAssertFalse(slot.show(second))
    XCTAssertTrue(slot.dismiss(first))
    XCTAssertFalse(slot.dismiss(first))
    XCTAssertFalse(slot.show(second))
    XCTAssertTrue(slot.closed(first))
    XCTAssertTrue(slot.show(second))
    XCTAssertFalse(slot.closed(first))
    XCTAssertFalse(slot.dismiss(first))
    XCTAssertTrue(slot.panel === second)
  }
}
