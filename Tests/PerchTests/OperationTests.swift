import XCTest
@testable import Perch

final class OperationTests: XCTestCase {
  @MainActor func testStackCancellationOnlyClearsItsOwnMembers() async {
    let first = Task<Void, Never> {}
    let other = Task<Void, Never> {}
    var operations: [Int: MergeStep] = [1: .checking(first), 2: .countdown(first, 3), 3: .checking(other), 4: .merging]
    XCTAssertTrue(MergeLook.of(operations[1], oneWay: false).busy)
    XCTAssertFalse(MergeLook.of(operations[2], oneWay: false).busy)
    XCTAssertEqual(operations[2]?.title, "Undo 3")
    XCTAssertFalse(operations.cancelMerge(4))
    XCTAssertTrue(operations.cancelMerge(2))
    XCTAssertEqual(Set(operations.keys), [3, 4])
    XCTAssertTrue(first.isCancelled)
    XCTAssertFalse(other.isCancelled)
  }

  func testProofCannotAuthorizeAnotherHead() {
    XCTAssertTrue(MergeStep.matches(head: "abc", proof: "abc"))
    XCTAssertFalse(MergeStep.matches(head: "abc", proof: "def"))
    XCTAssertFalse(MergeStep.matches(head: "", proof: ""))
    XCTAssertFalse(MergeStep.matches(head: "abc", proof: nil))
  }

  func testImageDemandPromotesInFlightWarmupOnce() {
    var loads = PictureLoads()
    XCTAssertTrue(loads.begin("one", show: false))
    XCTAssertFalse(loads.begin("one", show: false))
    XCTAssertFalse(loads.begin("one", show: true))
    XCTAssertFalse(loads.begin("one", show: true))
    XCTAssertTrue(loads.needsDecode("one"))
    loads.finish("one")
    XCTAssertFalse(loads.begin("one", show: false))
    XCTAssertTrue(loads.begin("one", show: true))
    XCTAssertTrue(loads.begin("two", show: false))
    XCTAssertFalse(loads.needsDecode("two"))
    XCTAssertTrue(loads.begin("two", show: true))
  }

  @MainActor func testManualUpdateJoinsExistingCheck() async {
    let checks = Updater.Checks()
    var calls = 0
    let first = checks.start { calls += 1; return .failed("offline") }
    let second = checks.start { calls += 1; return .current }
    XCTAssertEqual(first, second)
    guard case .failed("offline") = await second.value else { return XCTFail("reported a false current version") }
    XCTAssertEqual(calls, 1)
    let retry = checks.start { calls += 1; return .current }
    guard case .current = await retry.value else { return XCTFail("retry failed") }
    XCTAssertEqual(calls, 2)
  }
}
