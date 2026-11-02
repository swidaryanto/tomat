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

/// Mini strip's third choice replaces the old Show side tab toggle.
final class MiniStripStyleTests: XCTestCase {
    func testOnlySideTabModeShowsTheEdgeTab() {
        XCTAssertTrue(Pref.MiniStyle.showsSideTab(Pref.MiniStyle.sideTab))
        XCTAssertFalse(Pref.MiniStyle.showsSideTab(Pref.MiniStyle.device))
        XCTAssertFalse(Pref.MiniStyle.showsSideTab(Pref.MiniStyle.minimal))
        XCTAssertFalse(Pref.MiniStyle.showsSideTab(""))
    }

    func testDefaultOnSideTabBecomesTheMiniStripMode() throws {
        let (defaults, name) = try freshDefaults()
        defaults.register(defaults: [Pref.showSideTab: true, Pref.miniStyle: Pref.MiniStyle.device])
        Pref.migrateSideTabPreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: Pref.miniStyle), Pref.MiniStyle.sideTab)
        XCTAssertTrue(Pref.showsSideTab(in: defaults))
        XCTAssertNil(defaults.persistentDomain(forName: name)?[Pref.showSideTab])
        XCTAssertNotNil(defaults.object(forKey: Pref.miniStripSideTabMigrated))
        defaults.removePersistentDomain(forName: name)
    }

    func testSideTabOnReplacesASavedDeviceOrMinimalChoice() throws {
        let (defaults, name) = try freshDefaults()
        defaults.register(defaults: [Pref.showSideTab: true])
        defaults.set(true, forKey: Pref.showSideTab)
        defaults.set(Pref.MiniStyle.minimal, forKey: Pref.miniStyle)
        Pref.migrateSideTabPreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: Pref.miniStyle), Pref.MiniStyle.sideTab)
        defaults.removePersistentDomain(forName: name)
    }

    func testSideTabOffKeepsTheFloatingStrip() throws {
        let (defaults, name) = try freshDefaults()
        defaults.register(defaults: [Pref.showSideTab: true, Pref.miniStyle: Pref.MiniStyle.device])
        defaults.set(false, forKey: Pref.showSideTab)
        defaults.set(Pref.MiniStyle.minimal, forKey: Pref.miniStyle)
        Pref.migrateSideTabPreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: Pref.miniStyle), Pref.MiniStyle.minimal)
        XCTAssertFalse(Pref.showsSideTab(in: defaults))
        XCTAssertNil(defaults.persistentDomain(forName: name)?[Pref.showSideTab])
        defaults.removePersistentDomain(forName: name)
    }

    func testALaterMiniStripChoiceSurvivesTheNextLaunch() throws {
        let (defaults, name) = try freshDefaults()
        defaults.register(defaults: [Pref.showSideTab: true])
        Pref.migrateSideTabPreference(in: defaults)
        defaults.set(Pref.MiniStyle.device, forKey: Pref.miniStyle)
        Pref.migrateSideTabPreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: Pref.miniStyle), Pref.MiniStyle.device)
        XCTAssertFalse(Pref.showsSideTab(in: defaults))
        defaults.removePersistentDomain(forName: name)
    }

    private func freshDefaults() throws -> (UserDefaults, String) {
        let name = "TomatTests.miniStrip.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }
}

/// Phase of the pill. The panel reads this off the timer; the mapping itself is pure.
final class SideTabKindTests: XCTestCase {
    func testFocusDimsWhenPaused() {
        let running = SideTabKind.resolve(phase: .focus, running: true, overtime: false)
        let paused = SideTabKind.resolve(phase: .focus, running: false, overtime: false)
        XCTAssertEqual(running, .focusRunning)
        XCTAssertFalse(running.dimmed)
        XCTAssertEqual(paused, .focusPaused)
        XCTAssertTrue(paused.dimmed)
        XCTAssertEqual(SideTabKind.pausedOpacity, 0.45)
    }

    func testBreaksUseTheirOwnState() {
        XCTAssertEqual(SideTabKind.resolve(phase: .shortBreak, running: true, overtime: false), .breakRunning)
        XCTAssertEqual(SideTabKind.resolve(phase: .longBreak, running: false, overtime: false), .breakPaused)
        XCTAssertFalse(SideTabKind.breakRunning.dimmed)
        XCTAssertTrue(SideTabKind.breakPaused.dimmed)
    }

    func testOvertimeWinsOverThePhase() {
        XCTAssertEqual(SideTabKind.resolve(phase: .focus, running: true, overtime: true), .overtimeRunning)
        XCTAssertEqual(SideTabKind.resolve(phase: .shortBreak, running: false, overtime: true), .overtimePaused)
        XCTAssertFalse(SideTabKind.overtimeRunning.dimmed)
        XCTAssertTrue(SideTabKind.overtimePaused.dimmed)
    }
}

/// The line under the digits. Same cream mark for focus and breaks; nothing once time is up.
final class SideTabProgressTests: XCTestCase {
    func testFullAtTheStartAndShorterAsTimePasses() {
        let full = SideTabProgress.fraction(remaining: TimeInterval(25 * 60), duration: TimeInterval(25 * 60), isOvertime: false)
        let half = SideTabProgress.fraction(remaining: TimeInterval(12.5 * 60), duration: TimeInterval(25 * 60), isOvertime: false)
        XCTAssertEqual(full, 1, accuracy: 0.0001)
        XCTAssertEqual(half, 0.5, accuracy: 0.0001)
        XCTAssertEqual(SideTabProgress.width(fraction: full), CGFloat(18))
        XCTAssertEqual(SideTabProgress.width(fraction: half), CGFloat(9))
    }

    func testEmptyWhenTheSessionEnds() {
        XCTAssertEqual(SideTabProgress.fraction(remaining: 0, duration: TimeInterval(25 * 60), isOvertime: false), 0)
        XCTAssertEqual(SideTabProgress.width(fraction: 0), CGFloat(0))
    }

    func testHiddenInOvertimeAndForAZeroDuration() {
        XCTAssertEqual(SideTabProgress.fraction(remaining: 0, duration: TimeInterval(25 * 60), isOvertime: true), 0)
        XCTAssertEqual(SideTabProgress.fraction(remaining: 10, duration: 0, isOvertime: false), 0)
        XCTAssertEqual(SideTabProgress.fraction(remaining: .nan, duration: 60, isOvertime: false), 0)
    }

    func testClampsAFractionPastTheEnds() {
        XCTAssertEqual(SideTabProgress.fraction(remaining: 90, duration: 60, isOvertime: false), 1)
        XCTAssertEqual(SideTabProgress.width(fraction: 2), SideTabProgress.fullWidth)
        XCTAssertEqual(SideTabProgress.width(fraction: .nan), CGFloat(0))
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

/// Saved opacities from the old 10% slider land on 20%, 60%, or 100%.
final class FloatOpacityTests: XCTestCase {
    func testStopsStayPut() {
        XCTAssertEqual(Pref.snappedFloatOpacity(0.2), 0.2)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.6), 0.6)
        XCTAssertEqual(Pref.snappedFloatOpacity(1), 1)
    }

    func testOldStepsSnapToTheNearestStop() {
        XCTAssertEqual(Pref.snappedFloatOpacity(0.3), 0.2)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.4), 0.6)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.5), 0.6)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.7), 0.6)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.8), 1)
        XCTAssertEqual(Pref.snappedFloatOpacity(0.9), 1)
    }

    func testOutOfRangeSnapsToAnEnd() {
        XCTAssertEqual(Pref.snappedFloatOpacity(0), 0.2)
        XCTAssertEqual(Pref.snappedFloatOpacity(1.4), 1)
        XCTAssertEqual(Pref.snappedFloatOpacity(.nan), 0.6)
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

    /// Side tab mode never puts the main window on the floating level, so the tab must use this
    /// predicate itself. It is the same rule that fades Device and Minimal.
    func testOpacityAppliesMatchesTheDeviceFloatSetting() {
        XCTAssertFalse(SideTabOpacity.opacityApplies(floatOnTop: "never", timerRunning: true))
        XCTAssertFalse(SideTabOpacity.opacityApplies(floatOnTop: "running", timerRunning: false))
        XCTAssertTrue(SideTabOpacity.opacityApplies(floatOnTop: "running", timerRunning: true))
        XCTAssertTrue(SideTabOpacity.opacityApplies(floatOnTop: "always", timerRunning: false))
        let floating = SideTabOpacity.opacityApplies(floatOnTop: "running", timerRunning: true)
        XCTAssertEqual(SideTabOpacity.alpha(floating: floating, pointerInside: false, floatOpacity: 0.4), CGFloat(0.4))
        XCTAssertEqual(SideTabOpacity.alpha(floating: floating, pointerInside: true, floatOpacity: 0.4), CGFloat(1))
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

    func testClickOpensTheListUnlessThatListIsAlreadyUp() {
        XCTAssertTrue(SideTabChrome.opensExpandedList(expandedListVisible: false))
        XCTAssertFalse(SideTabChrome.opensExpandedList(expandedListVisible: true))
    }

    func testOpenedListSurvivesATickWhileTheWindowIsNotVisibleYet() {
        XCTAssertTrue(SideTabChrome.keepsExpandedList(presentingExpandedList: true))
        XCTAssertFalse(SideTabChrome.keepsExpandedList(presentingExpandedList: false))
    }
}

/// Play tucks a visible window into the tab. Side tab mode never installs the mini strip.
final class SideTabGenieTests: XCTestCase {
    func testReduceMotionOnlyFades() {
        XCTAssertFalse(SideTabGenie.animatesFrame(reduceMotion: true))
        XCTAssertTrue(SideTabGenie.animatesFrame(reduceMotion: false))
    }

    func testSideTabModeNeverUsesTheMiniStrip() {
        XCTAssertFalse(SideTabGenie.allowsMiniStrip(sideTabMode: true))
        XCTAssertTrue(SideTabGenie.allowsMiniStrip(sideTabMode: false))
    }

    func testPlayTucksAVisibleWindowButAnOpenedListStays() {
        XCTAssertTrue(SideTabGenie.tucksOnSession(
            sideTabMode: true, sessionActive: true, windowVisible: true, listHeldOpen: false))
        XCTAssertFalse(SideTabGenie.tucksOnSession(
            sideTabMode: true, sessionActive: true, windowVisible: true, listHeldOpen: true))
        XCTAssertFalse(SideTabGenie.tucksOnSession(
            sideTabMode: true, sessionActive: false, windowVisible: true, listHeldOpen: false))
        XCTAssertFalse(SideTabGenie.tucksOnSession(
            sideTabMode: false, sessionActive: true, windowVisible: true, listHeldOpen: false))
        XCTAssertFalse(SideTabGenie.tucksOnSession(
            sideTabMode: true, sessionActive: true, windowVisible: false, listHeldOpen: false))
    }

    func testGenieDuration() {
        XCTAssertEqual(SideTabGenie.duration, 0.3, accuracy: 0.0001)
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
