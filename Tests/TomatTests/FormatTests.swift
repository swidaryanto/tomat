import XCTest
@testable import Tomat

/// Menu bar, notch, and device clocks all go through `formatClock`.
/// Focus can run to 120 minutes and a new task to 180, so the hour form has to hold.
final class FormatClockTests: XCTestCase {
    func testWholeMinutesStayOnTheMinute() {
        XCTAssertEqual(formatClock(0), "00:00")
        XCTAssertEqual(formatClock(60), "01:00")
        XCTAssertEqual(formatClock(61), "01:01")
        XCTAssertEqual(formatClock(25 * 60), "25:00")
    }

    func testRoundsUpSoAFractionStillLeftDoesNotReadAsZero() {
        XCTAssertEqual(formatClock(0.01), "00:01")
        XCTAssertEqual(formatClock(59.2), "01:00")
        XCTAssertEqual(formatClock(24 * 60 + 12.2), "24:13")
    }

    func testAnExactSecondDoesNotRoundUpFurther() {
        XCTAssertEqual(formatClock(1), "00:01")
        XCTAssertEqual(formatClock(3599), "59:59")
    }

    func testHourFormStartsAtOneHour() {
        XCTAssertEqual(formatClock(3599.2), "1:00:00")
        XCTAssertEqual(formatClock(3600), "1:00:00")
        XCTAssertEqual(formatClock(3661), "1:01:01")
        XCTAssertEqual(formatClock(3661.2), "1:01:02")
        // Settings: focus tops out at 120 minutes, a new task at 180.
        XCTAssertEqual(formatClock(120 * 60), "2:00:00")
        XCTAssertEqual(formatClock(180 * 60), "3:00:00")
    }
}

/// Task duration menu and the pip label (`25m`, `1h`, `1h 30m`).
final class FormatPlannedTests: XCTestCase {
    func testMinutesOnlyBelowAnHour() {
        XCTAssertEqual(formatPlanned(0), "0m")
        XCTAssertEqual(formatPlanned(5), "5m")
        XCTAssertEqual(formatPlanned(25), "25m")
        XCTAssertEqual(formatPlanned(59), "59m")
    }

    func testHoursDropAZeroRemainder() {
        XCTAssertEqual(formatPlanned(60), "1h")
        XCTAssertEqual(formatPlanned(90), "1h 30m")
        XCTAssertEqual(formatPlanned(120), "2h")
        XCTAssertEqual(formatPlanned(150), "2h 30m")
        XCTAssertEqual(formatPlanned(180), "3h")
    }
}
