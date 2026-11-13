import AppKit
import XCTest
@testable import Tomat

/// 185×34, top edge flush with the screen, centered. A display whose origin isn't zero stays put the same way.
final class NotchStripPlacementTests: XCTestCase {
    func testFlushWithTheTopOfTheMainScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NotchStripPlacement.frame(on: screen)
        XCTAssertEqual(frame.width, NotchStripGeometry.width)
        XCTAssertEqual(frame.height, NotchStripGeometry.height)
        XCTAssertEqual(frame.width, 185, accuracy: 0.001)
        XCTAssertEqual(frame.height, 34, accuracy: 0.001)
        XCTAssertEqual(frame.maxY, screen.maxY, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
    }

    func testAShiftedDisplayKeepsTheTopEdgeAndTheCenter() {
        let screen = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let frame = NotchStripPlacement.frame(on: screen)
        XCTAssertEqual(frame.maxY, screen.maxY, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.minY, screen.maxY - 34, accuracy: 0.001)
    }
}

/// Silhouette from the mockup. y increases downward, origin at the top-left, same as the shape SwiftUI fills.
final class NotchStripShapeTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: NotchStripGeometry.width, height: NotchStripGeometry.height)

    func testMeasuredRadii() {
        XCTAssertEqual(NotchStripGeometry.topFlare, 6)
        XCTAssertEqual(NotchStripGeometry.bottomRadius, 11)
        XCTAssertEqual(NotchStripGeometry.contentInset, 16)
    }

    func testBodyAndEndsAreFilled() {
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: rect.midX, y: rect.midY), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: rect.midX, y: 1), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: rect.midX, y: rect.height - 1), in: rect))
    }

    func testTopCornersFlarePastTheSideWalls() {
        let wall = NotchStripGeometry.topFlare
        // Beside the straight wall, mid-height: outside. Up in the ear: inside.
        XCTAssertFalse(NotchStripGeometry.contains(CGPoint(x: wall - 0.5, y: rect.midY), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: wall + 0.5, y: rect.midY), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: 0.4, y: 0.4), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: rect.width - 0.4, y: 0.4), in: rect))
        // The concave bite under each ear is clear, so the menu bar shows through.
        XCTAssertFalse(NotchStripGeometry.contains(CGPoint(x: 0.8, y: 4), in: rect))
        XCTAssertFalse(NotchStripGeometry.contains(CGPoint(x: rect.width - 0.8, y: 4), in: rect))
    }

    func testBottomCornersAreRoundedOff() {
        XCTAssertFalse(NotchStripGeometry.contains(CGPoint(x: 0.8, y: rect.height - 0.8), in: rect))
        XCTAssertFalse(NotchStripGeometry.contains(CGPoint(x: rect.width - 0.8, y: rect.height - 0.8), in: rect))
        let flat = NotchStripGeometry.topFlare + NotchStripGeometry.bottomRadius
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: flat, y: rect.height - 1), in: rect))
        XCTAssertTrue(NotchStripGeometry.contains(CGPoint(x: rect.width - flat, y: rect.height - 1), in: rect))
    }
}

/// Countdown, and `+` the extra minutes once time is up. Same rounding as the menu bar clock.
final class NotchStripClockTests: XCTestCase {
    func testCountdown() {
        XCTAssertEqual(
            NotchStripClock.text(remaining: 24 * 60 + 13, overtime: 0, isOvertime: false),
            "24:13"
        )
    }

    func testRoundsUpLikeTheMenuBar() {
        XCTAssertEqual(
            NotchStripClock.text(remaining: 24 * 60 + 12.2, overtime: 0, isOvertime: false),
            "24:13"
        )
    }

    func testOvertimeCarriesAPlus() {
        XCTAssertEqual(
            NotchStripClock.text(remaining: 0, overtime: 65, isOvertime: true),
            "+01:05"
        )
    }
}

/// Above the menu bar, every Space, full-screen apps, and Exposé. It does not drag.
final class NotchStripChromeTests: XCTestCase {
    func testLevelAndSpaces() {
        XCTAssertEqual(NotchStripChrome.level, .statusBar)
        XCTAssertTrue(NotchStripChrome.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(NotchStripChrome.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(NotchStripChrome.collectionBehavior.contains(.stationary))
        XCTAssertTrue(NotchStripChrome.collectionBehavior.contains(.ignoresCycle))
    }

    func testBorderlessNonactivatingAndFixed() {
        XCTAssertTrue(NotchStripChrome.styleMask.contains(.borderless))
        XCTAssertTrue(NotchStripChrome.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(NotchStripChrome.styleMask.contains(.titled))
        XCTAssertFalse(NotchStripChrome.isMovable)
        XCTAssertFalse(NotchStripChrome.isMovableByWindowBackground)
    }
}
