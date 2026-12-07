import XCTest
@testable import Tomat

/// Thought-orb primitives transcribed from the TypeScript engine.
/// These lock the constants and the frame rules (drop, clamp, stable z-order).
final class OrbCoreTests: XCTestCase {
    func testHashStaysInTheUnitInterval() {
        XCTAssertEqual(hashD(0, 0), 0, accuracy: 1e-15)
        // Locks 12.9898, 78.233, and 43758.5453. A swapped constant moves this.
        XCTAssertEqual(hashD(1, 2), 0.07390410361767863, accuracy: 1e-9)
        XCTAssertNotEqual(hashD(1, 2), hashD(2, 1))
        for a in stride(from: -3.0, through: 3.0, by: 0.5) {
            for b in stride(from: -2.0, through: 2.0, by: 0.5) {
                let h = hashD(a, b)
                XCTAssertGreaterThanOrEqual(h, 0)
                XCTAssertLessThan(h, 1)
            }
        }
    }

    func testValueNoiseMatchesTheLatticeAndTheMidpoint() {
        XCTAssertEqual(vnoise(0, 0), hashD(0, 0), accuracy: 1e-15)
        XCTAssertEqual(vnoise(1, 2), hashD(1, 2), accuracy: 1e-12)
        let left = hashD(0, 0)
        let right = hashD(1, 0)
        // Smoothstep of 0.5 is 0.5, so the edge midpoint is the average of the corners.
        XCTAssertEqual(vnoise(0.5, 0), (left + right) / 2, accuracy: 1e-12)
        for x in stride(from: 0.0, through: 2.0, by: 0.25) {
            for y in stride(from: 0.0, through: 2.0, by: 0.25) {
                let n = vnoise(x, y)
                XCTAssertGreaterThanOrEqual(n, 0)
                XCTAssertLessThanOrEqual(n, 1)
            }
        }
    }

    func testFibonacciDirectionsAreUnitLengthAndSpreadPoleToPole() {
        let (x, y, z) = fibDir(0, 1)
        XCTAssertEqual(x, 1, accuracy: 1e-12)
        XCTAssertEqual(y, 0, accuracy: 1e-12)
        XCTAssertEqual(z, 0, accuracy: 1e-12)
        let n = 16
        var previousY = Double.greatestFiniteMagnitude
        for i in 0..<n {
            let (x, y, z) = fibDir(i, n)
            let length = (x * x + y * y + z * z).squareRoot()
            XCTAssertEqual(length, 1, accuracy: 1e-12)
            XCTAssertLessThan(y, previousY)
            previousY = y
        }
    }

    func testAngleDeltaIsTheShortestSignedTurn() {
        XCTAssertEqual(angleDelta(0, 0), 0, accuracy: 1e-15)
        XCTAssertEqual(angleDelta(.pi / 2, 0), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(angleDelta(0, .pi / 2), -.pi / 2, accuracy: 1e-12)
        XCTAssertEqual(angleDelta(0.1, 0.1 + 2 * .pi), 0, accuracy: 1e-9)
        // Within half a turn the sign follows a − b. Just past it, the result wraps.
        XCTAssertEqual(angleDelta(0, .pi - 0.1), -(.pi - 0.1), accuracy: 1e-9)
        XCTAssertEqual(angleDelta(0, .pi + 0.1), .pi - 0.1, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(abs(angleDelta(2.2, -2.2)), .pi + 1e-12)
    }

    func testLerpFracAndRadiusScale() {
        XCTAssertEqual(lerp(2, 10, 0.25), 4, accuracy: 1e-12)
        XCTAssertEqual(frac(1.25), 0.25, accuracy: 1e-12)
        XCTAssertEqual(frac(-1.25), 0.75, accuracy: 1e-12)
        XCTAssertEqual(frac(3), 0, accuracy: 1e-12)
        // Radii were tuned at 300pt. pow 1 is linear; a lower pow shrinks less.
        XCTAssertEqual(radiusScale(300, pow: 0.6), 1, accuracy: 1e-12)
        XCTAssertEqual(radiusScale(150, pow: 1), 0.5, accuracy: 1e-12)
        let eased = radiusScale(150, pow: 0.6)
        XCTAssertGreaterThan(eased, 0.5)
        XCTAssertLessThan(eased, 1)
    }

    func testProjectorAtZeroYawAndTilt() {
        let project = Projector(yaw: 0, tilt: 0, cx: 10, cy: 20, scale: 4)
        let right = project(1, 0, 0)
        XCTAssertEqual(right.0, 14, accuracy: 1e-12)
        XCTAssertEqual(right.1, 20, accuracy: 1e-12)
        XCTAssertEqual(right.2, 0, accuracy: 1e-12)
        let up = project(0, 1, 0)
        XCTAssertEqual(up.0, 10, accuracy: 1e-12)
        XCTAssertEqual(up.1, 16, accuracy: 1e-12)
        XCTAssertEqual(up.2, 0, accuracy: 1e-12)
    }

    func testFinalizeDropsFaintMarksClampsRadiusAndKeepsZTiesStable() {
        let dots = [
            OrbDot(x: 0, y: 0, z: 0, r: 1, white: 1),
            OrbDot(x: 1, y: 0, z: 0, r: 2, white: 0),
            OrbDot(x: 2, y: 0, z: -1, r: 0.1, white: 1),
            OrbDot(x: 3, y: 0, z: 1, r: 1, white: 1, a: 0.01),
        ]
        let lines = [
            OrbLine(x1: 0, y1: 0, x2: 1, y2: 1, white: 1, a: 0.02, w: 1),
            OrbLine(x1: 0, y1: 0, x2: 1, y2: 1, white: 1, a: 0.019, w: 1),
        ]
        let frame = finalizeFrame(dots, lines, rMin: 0.3)
        XCTAssertEqual(frame.dots.map(\.x), [2, 0, 1] as [Double])
        XCTAssertEqual(frame.dots.map(\.r), [0.3, 1, 2] as [Double])
        XCTAssertEqual(frame.lines.count, 1)
        XCTAssertEqual(frame.lines[0].a, 0.02)
    }
}

/// Preset scaling: count pairs go by √count, a zero layer stays off, extras override.
final class OrbPresetTests: XCTestCase {
    func testFullSizeOrbitKeepsTheBaseProfile() {
        let preset = resolvePreset(.working, .px64)
        XCTAssertEqual(preset.mode, .orbits)
        XCTAssertEqual(preset.speed, 1.885)
        XCTAssertEqual(opt(preset, "orbitN"), 12)
        XCTAssertEqual(opt(preset, "ghostN"), 40)
        XCTAssertEqual(opt(preset, "particles"), 3)
        XCTAssertEqual(opt(preset, "ghostR"), 0.9)
        XCTAssertNil(preset.opts["rSizeMul"])
    }

    func testSmallOrbitScalesCountsAndRadii() {
        let preset = resolvePreset(.working, .px20)
        XCTAssertEqual(preset.speed, 3.9)
        XCTAssertEqual(opt(preset, "orbitN"), 3)      // 12 × 0.238 → 3
        XCTAssertEqual(opt(preset, "ghostN"), 10)     // 40 × 0.238 → 10
        XCTAssertEqual(opt(preset, "particles"), 3)   // not a count key
        XCTAssertEqual(opt(preset, "ghostR"), 0.9 * 2.4)
        XCTAssertEqual(opt(preset, "partR"), 1.2 * 2.4)
        XCTAssertEqual(opt(preset, "rSizeMul"), 2.4)
        XCTAssertEqual(opt(preset, "rMin"), 0.3)
    }

    func testWaveCountPairScalesBySquareRoot() {
        let preset = resolvePreset(.listening, .px64)
        XCTAssertEqual(preset.mode, .wave)
        XCTAssertEqual(preset.speed, 4.388)
        XCTAssertEqual(opt(preset, "rings"), 9)       // 15 × √0.341 → 9
        XCTAssertEqual(opt(preset, "lonDensity"), 23) // 40 × √0.341 → 23
        XCTAssertEqual(opt(preset, "rBase"), 0.6)     // size multiplier is 1
        XCTAssertNil(preset.opts["rSizeMul"])
    }

    func testGlobeCountPairAndExtraKeys() {
        let preset = resolvePreset(.searching, .px20)
        XCTAssertEqual(preset.mode, .globe)
        XCTAssertEqual(opt(preset, "latRings"), 6)    // 17 × √0.105 → 6
        XCTAssertEqual(opt(preset, "lonDensity"), 14) // 44 × √0.105 → 14
        XCTAssertEqual(opt(preset, "scanMul"), 4.335)
        XCTAssertEqual(opt(preset, "dimBase"), 0.45)
    }

    func testRingKeepsAZeroGhostLayerAndRoundsHalfAwayFromZero() {
        let full = resolvePreset(.breathing, .px64)
        XCTAssertEqual(full.mode, .ring)
        XCTAssertEqual(opt(full, "ghostN"), 0) // scaling must not resurrect the ghost sphere
        XCTAssertEqual(opt(full, "lanes"), 3)  // 5 × √0.25 = 2.5 → 3
        XCTAssertEqual(opt(full, "segs"), 44)
        XCTAssertEqual(opt(full, "faceOn"), 1)
        XCTAssertEqual(opt(full, "bandMul"), 3.627)
        XCTAssertEqual(opt(full, "wobMul"), 0.368)
        XCTAssertEqual(opt(full, "rBase"), 1.1 * 0.956)
        XCTAssertEqual(opt(full, "rSizeMul"), 0.956)

        let small = resolvePreset(.breathing, .px20)
        XCTAssertEqual(opt(small, "ghostN"), 0)
        XCTAssertEqual(opt(small, "lanes"), 2) // 5 × √0.028 rounds to 1, then the floor keeps 2
        XCTAssertEqual(opt(small, "segs"), 15)
    }

    func testMorphScalesIconDensityButNotTheRadiusFloor() {
        let preset = resolvePreset(.shaping, .px20)
        XCTAssertEqual(preset.mode, .morph)
        XCTAssertEqual(preset.speed, 2.08)
        XCTAssertEqual(opt(preset, "iconD"), 0.53)
        XCTAssertEqual(opt(preset, "spread"), 1.45)
        XCTAssertEqual(opt(preset, "rDot"), 0.021 * 1.011)
        XCTAssertEqual(opt(preset, "rMin"), 0.25)
        XCTAssertEqual(opt(preset, "rSizeMul"), 1.011)
    }

    func testResolveIsStableAcrossCalls() {
        let first = resolvePreset(.composing, .px64)
        let second = resolvePreset(.composing, .px64)
        XCTAssertEqual(first.mode, second.mode)
        XCTAssertEqual(first.speed, second.speed)
        XCTAssertEqual(first.opts, second.opts)
        XCTAssertEqual(opt(first, "lanes"), 3) // 5 × √0.25 = 2.5 → 3
        XCTAssertEqual(opt(first, "spin"), 0)
    }

    private func opt(_ preset: ResolvedPreset, _ key: String, file: StaticString = #filePath, line: UInt = #line) -> Double {
        guard let value = preset.opts[key] else {
            XCTFail("missing \(key)", file: file, line: line)
            return .nan
        }
        return value
    }
}
