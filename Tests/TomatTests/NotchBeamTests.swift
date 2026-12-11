import XCTest
@testable import Tomat

/// The notch beam's head. A 9s cycle cruises for 3s (a quarter lap at 1/12 lap per second),
/// then a raised-cosine bump adds one full lap over the remaining 6s. The slow cruise
/// keeps going during the bump, so each cycle advances 1.25 laps. Nothing here tests pixels.
final class NotchBeamHeadTests: XCTestCase {
    func testCruiseIsAQuarterLapInThreeSeconds() {
        XCTAssertEqual(NotchBeam.headPosition(0), 0, accuracy: 1e-12)
        XCTAssertEqual(NotchBeam.headPosition(1.5), 0.125, accuracy: 1e-12)
        XCTAssertEqual(NotchBeam.headPosition(3), 0.25, accuracy: 1e-12)
        // Still the cruise: equal steps, 1/12 lap per second, right up to the bump.
        for step in stride(from: 0.0, through: 3.0, by: 0.25) {
            XCTAssertEqual(NotchBeam.headPosition(step), step / 12, accuracy: 1e-12)
        }
    }

    func testBumpMidpointAndCycleEnds() {
        // Slow cruise has contributed half a lap by 6s, and the symmetric bump another half,
        // so the head sits on a whole lap. One cycle later the extra quarter remains.
        XCTAssertEqual(NotchBeam.headPosition(6), 0, accuracy: 1e-9)
        XCTAssertEqual(NotchBeam.headPosition(9), 0.75, accuracy: 1e-9)
        XCTAssertEqual(NotchBeam.headPosition(18), 0.5, accuracy: 1e-9)
        XCTAssertEqual(NotchBeam.headPosition(27), 0.25, accuracy: 1e-9)
        XCTAssertEqual(NotchBeam.headPosition(36), 0, accuracy: 1e-9)
        // 400 cycles × 1.25 laps is a whole number, so an hour of the same motion is still at 0.
        XCTAssertEqual(NotchBeam.headPosition(3600), 0, accuracy: 1e-9)
    }

    func testBumpIsSymmetricAroundItsMiddle() {
        // Within the first cycle the head travels 1.75 laps and crosses 1 once, at t = 6.
        // A symmetric speed bump plus a constant cruise makes t = 3+x and t = 9−x sum to 2.
        for x in stride(from: 0.0, through: 3.0, by: 0.25) {
            let sum = unwrappedFirstCycle(3 + x) + unwrappedFirstCycle(9 - x)
            XCTAssertEqual(sum, 2, accuracy: 1e-9, "x=\(x)")
        }
    }

    func testFractionStaysInRangeAndDoesNotJump() {
        var previous = NotchBeam.headPosition(0)
        let dt = 0.01
        // Peak speed is 5/12 lap per second (cruise 1/12 plus the bump's 1/3 at mid-lap).
        let fastestStep = (5.0 / 12.0) * dt + 1e-6
        for i in 1...1800 {
            let t = Double(i) * dt
            let position = NotchBeam.headPosition(t)
            XCTAssertGreaterThanOrEqual(position, 0)
            XCTAssertLessThan(position, 1)
            var forward = position - previous
            if forward < 0 { forward += 1 }
            XCTAssertLessThanOrEqual(forward, fastestStep)
            previous = position
        }
    }

    /// Lap count inside the first cycle. The wrapped fraction drops through 0 at t = 6.
    private func unwrappedFirstCycle(_ t: Double) -> Double {
        let wrapped = NotchBeam.headPosition(t)
        return t >= 6 ? wrapped + 1 : wrapped
    }
}
