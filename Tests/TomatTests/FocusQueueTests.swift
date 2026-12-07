import XCTest
@testable import Tomat

/// The focus strip's "Up next" line. It must name the unfinished task after
/// the one on the timer, not whichever open task happens to be first.
final class FocusQueueTests: XCTestCase {
    func testTaskAfterTheCurrentOneWinsOverAnEarlierOne() {
        let write = task("Write")
        let review = task("Review")
        let ship = task("Ship")
        XCTAssertEqual(
            FocusQueue.upNextTitle(tasks: [write, review, ship], activeID: review.id),
            "Ship"
        )
    }

    func testDoneTasksBetweenAreSkipped() {
        let write = task("Write")
        let review = task("Review", done: true)
        let ship = task("Ship")
        XCTAssertEqual(
            FocusQueue.upNextTitle(tasks: [write, review, ship], activeID: write.id),
            "Ship"
        )
    }

    func testLastOpenTaskWrapsToAnEarlierOne() {
        let write = task("Write")
        let review = task("Review", done: true)
        let ship = task("Ship")
        XCTAssertEqual(
            FocusQueue.upNextTitle(tasks: [write, review, ship], activeID: ship.id),
            "Write"
        )
    }

    func testOnlyOpenTaskHasNothingUpNext() {
        let write = task("Write")
        let review = task("Review", done: true)
        XCTAssertNil(FocusQueue.upNextTitle(tasks: [write, review], activeID: write.id))
    }

    func testNoActiveTaskUsesTheFirstUnfinishedOne() {
        let write = task("Write", done: true)
        let review = task("Review")
        XCTAssertEqual(FocusQueue.upNextTitle(tasks: [write, review], activeID: nil), "Review")
    }

    func testMissingActiveTaskUsesTheFirstUnfinishedOne() {
        let review = task("Review")
        XCTAssertEqual(FocusQueue.upNextTitle(tasks: [review], activeID: UUID()), "Review")
    }

    func testEmptyListHasNothingUpNext() {
        XCTAssertNil(FocusQueue.upNextTitle(tasks: [], activeID: nil))
    }

    private func task(_ title: String, done: Bool = false) -> TaskItem {
        TaskItem(title: title, minutes: 25, done: done)
    }
}
