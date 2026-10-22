import XCTest
@testable import Tomat

/// The edge tab is visible only while the setting is on and a session is running or paused.
final class SideTabVisibilityTests: XCTestCase {
    func testHiddenWhenTheSettingIsOff() {
        XCTAssertFalse(SideTabVisibility.shown(preferenceOn: false, sessionActive: true))
        XCTAssertFalse(SideTabVisibility.shown(preferenceOn: false, sessionActive: false))
    }

    func testHiddenWhileIdle() {
        XCTAssertFalse(SideTabVisibility.shown(preferenceOn: true, sessionActive: false))
    }

    func testShownWhileRunningOrPaused() {
        XCTAssertTrue(SideTabVisibility.shown(preferenceOn: true, sessionActive: true))
    }
}

/// Colour and motion of the pill. The panel reads this off the timer; the mapping itself is pure.
final class SideTabKindTests: XCTestCase {
    func testFocusPulsesWhileRunningAndDimsWhenPaused() {
        let running = SideTabKind.resolve(phase: .focus, running: true, overtime: false)
        let paused = SideTabKind.resolve(phase: .focus, running: false, overtime: false)
        XCTAssertEqual(running, .focusRunning)
        XCTAssertTrue(running.pulses)
        XCTAssertFalse(running.dimmed)
        XCTAssertEqual(paused, .focusPaused)
        XCTAssertFalse(paused.pulses)
        XCTAssertTrue(paused.dimmed)
    }

    func testBreaksUseTheirOwnState() {
        XCTAssertEqual(SideTabKind.resolve(phase: .shortBreak, running: true, overtime: false), .breakRunning)
        XCTAssertEqual(SideTabKind.resolve(phase: .longBreak, running: false, overtime: false), .breakPaused)
        XCTAssertTrue(SideTabKind.breakRunning.pulses)
        XCTAssertTrue(SideTabKind.breakPaused.dimmed)
    }

    func testOvertimeWinsOverThePhase() {
        XCTAssertEqual(SideTabKind.resolve(phase: .focus, running: true, overtime: true), .overtimeRunning)
        XCTAssertEqual(SideTabKind.resolve(phase: .shortBreak, running: false, overtime: true), .overtimePaused)
        XCTAssertTrue(SideTabKind.overtimeRunning.pulses)
        XCTAssertTrue(SideTabKind.overtimePaused.dimmed)
    }

    func testOvertimePulsesFasterAndBreaksStayCalm() {
        let focus = SideTabKind.resolve(phase: .focus, running: true, overtime: false)
        let overtime = SideTabKind.resolve(phase: .focus, running: true, overtime: true)
        XCTAssertLessThan(overtime.pulseSeconds, focus.pulseSeconds)
        XCTAssertEqual(focus.pulseSeconds, 1.15)
        XCTAssertEqual(SideTabKind.focusPaused.pulseSeconds, 0)
        XCTAssertTrue(SideTabKind.breakRunning.calmDot)
        XCTAssertTrue(SideTabKind.breakPaused.calmDot)
        XCTAssertFalse(focus.calmDot)
        XCTAssertFalse(overtime.calmDot)
    }
}

final class SideTabClockTests: XCTestCase {
    func testStacksRemainingMinutesOverSeconds() {
        let readout = SideTabClock.readout(remaining: 23 * 60 + 11, overtime: 0, isOvertime: false)
        XCTAssertEqual(readout.minutes, "23")
        XCTAssertEqual(readout.seconds, "11")
    }

    func testOvertimeUsesTheExtraTime() {
        let readout = SideTabClock.readout(remaining: 0, overtime: 65, isOvertime: true)
        XCTAssertEqual(readout.minutes, "01")
        XCTAssertEqual(readout.seconds, "05")
    }

    func testRoundsUpLikeTheMainClock() {
        let readout = SideTabClock.readout(remaining: 23 * 60 + 10.2, overtime: 0, isOvertime: false)
        XCTAssertEqual(readout.minutes, "23")
        XCTAssertEqual(readout.seconds, "11")
    }
}

/// Hover matches the device window: faded only while floating and the pointer is outside.
final class SideTabOpacityTests: XCTestCase {
    func testSolidOnHoverAndWhenNotFloating() {
        let faded = SideTabOpacity.alpha(floating: true, pointerInside: false, floatOpacity: 0.6)
        XCTAssertEqual(faded, CGFloat(0.6))
        XCTAssertEqual(SideTabOpacity.alpha(floating: true, pointerInside: true, floatOpacity: 0.6), CGFloat(1))
        XCTAssertEqual(SideTabOpacity.alpha(floating: false, pointerInside: false, floatOpacity: 0.6), CGFloat(1))
    }
}

/// The compact floating strip yields to the edge tab, and comes back when the tab is gone.
final class SideTabChromeTests: XCTestCase {
    func testMiniTimerHidesWhileTheSideTabIsUp() {
        XCTAssertTrue(SideTabChrome.hideMiniTimer(sideTabVisible: true, windowIsMini: true, userHeldOpen: false))
    }

    func testFullWindowAndAnOpenedWindowStay() {
        XCTAssertFalse(SideTabChrome.hideMiniTimer(sideTabVisible: true, windowIsMini: false, userHeldOpen: false))
        XCTAssertFalse(SideTabChrome.hideMiniTimer(sideTabVisible: true, windowIsMini: true, userHeldOpen: true))
    }

    func testMiniTimerReturnsWhenTheSideTabIsGone() {
        XCTAssertFalse(SideTabChrome.hideMiniTimer(sideTabVisible: false, windowIsMini: true, userHeldOpen: false))
    }
}

/// Docking math: flush to the right edge, centered by default, and the saved fraction survives a new screen.
final class SideTabPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testDefaultFractionIsCentered() {
        XCTAssertEqual(SideTabPlacement.fraction(stored: nil), 0.5)
        XCTAssertEqual(SideTabPlacement.fraction(stored: .nan), 0.5)
        XCTAssertEqual(SideTabPlacement.fraction(stored: .infinity), 0.5)
    }

    func testFractionClamps() {
        XCTAssertEqual(SideTabPlacement.fraction(stored: -0.2), 0)
        XCTAssertEqual(SideTabPlacement.fraction(stored: 1.4), 1)
        XCTAssertEqual(SideTabPlacement.fraction(stored: 0.25), 0.25)
    }

    func testMissingStoredFractionReadsAsCentered() throws {
        let name = "TomatTests.sideTab.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        XCTAssertNil(defaults.object(forKey: Pref.sideTabFraction))
        XCTAssertEqual(SideTabPlacement.storedFraction(in: defaults), 0.5)
        defaults.set(0.2, forKey: Pref.sideTabFraction)
        XCTAssertEqual(SideTabPlacement.storedFraction(in: defaults), 0.2)
        defaults.set(1.5, forKey: Pref.sideTabFraction)
        XCTAssertEqual(SideTabPlacement.storedFraction(in: defaults), 1)
        defaults.removePersistentDomain(forName: name)
    }

    func testFrameIsFlushRightAndCentered() {
        let frame = SideTabPlacement.frame(on: screen, fraction: 0.5)
        XCTAssertEqual(frame.width, SideTabPlacement.width)
        XCTAssertEqual(frame.height, SideTabPlacement.height)
        XCTAssertEqual(frame.maxX, screen.maxX, accuracy: 0.001)
        XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.001)
    }

    func testTopAndBottomSitOnTheScreen() {
        let top = SideTabPlacement.frame(on: screen, fraction: 0)
        XCTAssertEqual(top.maxY, screen.maxY, accuracy: 0.001)
        XCTAssertEqual(top.maxX, screen.maxX, accuracy: 0.001)
        let bottom = SideTabPlacement.frame(on: screen, fraction: 1)
        XCTAssertEqual(bottom.minY, screen.minY, accuracy: 0.001)
        XCTAssertEqual(bottom.maxX, screen.maxX, accuracy: 0.001)
    }

    func testDragClampsOntoTheScreen() {
        let high = SideTabPlacement.frame(on: screen, originY: 10_000)
        XCTAssertEqual(high.maxY, screen.maxY, accuracy: 0.001)
        XCTAssertEqual(high.maxX, screen.maxX, accuracy: 0.001)
        let low = SideTabPlacement.frame(on: screen, originY: -10_000)
        XCTAssertEqual(low.minY, screen.minY, accuracy: 0.001)
    }

    func testFractionRoundTripsThroughTheFrame() {
        let fraction = 0.25
        let frame = SideTabPlacement.frame(on: screen, fraction: fraction)
        XCTAssertEqual(SideTabPlacement.fraction(forOriginY: frame.minY, on: screen), fraction, accuracy: 0.0001)
    }

    func testANewScreenKeepsTheFractionFlushRight() {
        let fraction = 0.2
        let next = CGRect(x: 80, y: 40, width: 1920, height: 1080)
        let frame = SideTabPlacement.frame(on: next, fraction: fraction)
        XCTAssertEqual(frame.maxX, next.maxX, accuracy: 0.001)
        XCTAssertEqual(SideTabPlacement.fraction(forOriginY: frame.minY, on: next), fraction, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(frame.minY, next.minY)
        XCTAssertLessThanOrEqual(frame.maxY, next.maxY)
    }
}
