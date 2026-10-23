import CoreGraphics
import XCTest
@testable import Tomat

/// The genie mesh is pure geometry. These cases are the ones the Mac self-test also asks of the animator.
final class GenieMeshTests: XCTestCase {
    private let tab = CGRect(x: 1410, y: 420, width: 30, height: 60)

    func testColumnCountStepsUpAbove800() {
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 800), 64)
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 800.1), 128)
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 480), 64)
    }

    func testRestPoseIsTheWindow() {
        let window = CGRect(x: 40, y: 520, width: 480, height: 300)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0)
        XCTAssertEqual(vertices.count, (columns + 1) * 2)
        for index in 0...columns {
            let u = CGFloat(index) / CGFloat(columns)
            let bottom = vertices[index * 2]
            let top = vertices[index * 2 + 1]
            XCTAssertEqual(bottom.x, window.minX + u * window.width, accuracy: 0.001)
            XCTAssertEqual(top.x, bottom.x, accuracy: 0.001)
            XCTAssertEqual(bottom.y, window.minY, accuracy: 0.001)
            XCTAssertEqual(top.y, window.maxY, accuracy: 0.001)
            XCTAssertEqual(bottom.u, u, accuracy: 0.0001)
            XCTAssertEqual(top.u, u, accuracy: 0.0001)
            XCTAssertEqual(bottom.v, 1, accuracy: 0.0001)
            XCTAssertEqual(top.v, 0, accuracy: 0.0001)
        }
    }

    func testRestPoseStaysTheWindowWhenItOverlapsTheTab() {
        let window = CGRect(x: 1300, y: 400, width: 200, height: 250)
        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        for index in 0...columns {
            let u = CGFloat(index) / CGFloat(columns)
            let bottom = vertices[index * 2]
            XCTAssertEqual(bottom.x, window.minX + u * window.width, accuracy: 0.001)
            XCTAssertEqual(bottom.y, window.minY, accuracy: 0.001)
            XCTAssertEqual(vertices[index * 2 + 1].y, window.maxY, accuracy: 0.001)
        }
    }

    func testEndPoseSitsInsideTheTab() {
        for window in windows {
            let vertices = GenieMesh.vertices(window: window, tab: tab, t: 1)
            for vertex in vertices {
                XCTAssertGreaterThanOrEqual(vertex.x, tab.minX - 0.05, "\(window)")
                XCTAssertLessThanOrEqual(vertex.x, tab.maxX + 0.05, "\(window)")
                XCTAssertGreaterThanOrEqual(vertex.y, tab.minY - 0.05, "\(window)")
                XCTAssertLessThanOrEqual(vertex.y, tab.maxY + 0.05, "\(window)")
            }
        }
    }

    func testColumnsStayMonotonicAndUpright() {
        for window in windows {
            for step in 0...20 {
                let t = CGFloat(step) / 20
                let vertices = GenieMesh.vertices(window: window, tab: tab, t: t)
                var previousX = -CGFloat.greatestFiniteMagnitude
                var index = 0
                while index + 1 < vertices.count {
                    let bottom = vertices[index]
                    let top = vertices[index + 1]
                    XCTAssertGreaterThanOrEqual(top.y, bottom.y - 0.001, "t \(t) \(window)")
                    XCTAssertGreaterThanOrEqual(bottom.x, previousX - 0.001, "t \(t) \(window)")
                    previousX = bottom.x
                    XCTAssertEqual(top.x, bottom.x, accuracy: 0.001)
                    index += 2
                }
            }
        }
    }

    func testRightSideBendsEarly() {
        let window = CGRect(x: 40, y: 520, width: 480, height: 300)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        // t ≈ 0.05: the right edge has started toward the tab. The left edge is still the window.
        let early = GenieMesh.vertices(window: window, tab: tab, t: 0.05)
        let earlyRightTop = early[columns * 2 + 1]
        let earlyRightBottom = early[columns * 2]
        XCTAssertEqual(early[1].y - early[0].y, window.height, accuracy: 1)
        XCTAssertEqual(early[0].x, window.minX, accuracy: 1)
        XCTAssertLessThan(earlyRightTop.y - earlyRightBottom.y, window.height * 0.85)
        XCTAssertGreaterThan(earlyRightBottom.x, window.maxX + 20)

        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0.25)
        let leftHeight = vertices[1].y - vertices[0].y
        let rightTop = vertices[columns * 2 + 1]
        let rightBottom = vertices[columns * 2]
        XCTAssertEqual(leftHeight, window.height, accuracy: 1)
        XCTAssertLessThan(rightTop.y - rightBottom.y, window.height * 0.75)
        XCTAssertGreaterThan(rightBottom.x, window.maxX + 20)

        // Halfway: the right side is bowed, and the body has not yet jumped into the tab.
        let mid = GenieMesh.vertices(window: window, tab: tab, t: 0.5)
        let midRightTop = mid[columns * 2 + 1]
        let midRightBottom = mid[columns * 2]
        XCTAssertLessThan(midRightTop.y - midRightBottom.y, window.height * 0.75)
        XCTAssertGreaterThan(midRightBottom.x, window.maxX + 20)
        XCTAssertLessThan(midRightBottom.x, tab.minX - 20)
        XCTAssertLessThan(mid[0].x, window.minX + window.width * 0.25)
        // Not a point yet, and the body has not moved. t = 0.75 must look different.
        XCTAssertGreaterThan(rightTop.y - rightBottom.y, window.height * 0.2)
        XCTAssertEqual(vertices[0].x, window.minX, accuracy: 1)
        let late = GenieMesh.vertices(window: window, tab: tab, t: 0.75)
        XCTAssertGreaterThan(late[0].x, window.minX + 40)
        XCTAssertGreaterThan(late[1].y - late[0].y, window.height * 0.5)
    }

    func testMeanXMovesTowardTheTab() {
        // The tab is on the right. Left, center, and right windows all travel that way.
        let placed = [
            CGRect(x: 40, y: 520, width: 480, height: 300),
            CGRect(x: 480, y: 500, width: 480, height: 320),
            CGRect(x: 980, y: 460, width: 360, height: 280),
        ]
        for window in placed {
            let start = meanX(window, 0)
            let mid = meanX(window, 0.5)
            let end = meanX(window, 1)
            XCTAssertGreaterThan(mid, start)
            XCTAssertGreaterThan(end, mid)
            XCTAssertGreaterThan(end, window.midX)
        }
    }

    func testFrameStatsPercentileAndDrops() {
        let samples = [10.0, 20.0, 30.0, 40.0]
        XCTAssertEqual(GenieMesh.FrameStats.percentile(samples, 0.5), 25, accuracy: 0.001)
        XCTAssertEqual(GenieMesh.FrameStats.percentile(samples, 0), 10, accuracy: 0.001)
        XCTAssertEqual(GenieMesh.FrameStats.percentile(samples, 1), 40, accuracy: 0.001)
        XCTAssertTrue(GenieMesh.FrameStats.percentile([], 0.5).isNaN)
        XCTAssertEqual(GenieMesh.FrameStats.droppedCount(samples), 1)
        XCTAssertEqual(GenieMesh.FrameStats.droppedCount([16.0, 16.0, 16.0]), 0)
    }

    private var windows: [CGRect] {
        [
            CGRect(x: 40, y: 520, width: 480, height: 300),
            CGRect(x: 480, y: 500, width: 480, height: 320),
            CGRect(x: 980, y: 460, width: 360, height: 280),
            CGRect(x: 20, y: 200, width: 900, height: 400),
            CGRect(x: 1200, y: 430, width: 180, height: 200),
            CGRect(x: 1300, y: 400, width: 200, height: 250),
            CGRect(x: 200, y: 800, width: 400, height: 220),
            // Far enough that the flat window has to slide in before the funnel (gap > 2.5× width).
            CGRect(x: 40, y: 200, width: 200, height: 180),
        ]
    }

    private func meanX(_ window: CGRect, _ t: CGFloat) -> CGFloat {
        let vertices = GenieMesh.vertices(window: window, tab: tab, t: t)
        var sum = CGFloat(0)
        var count = CGFloat(0)
        var index = 0
        while index < vertices.count {
            sum += vertices[index].x
            count += 1
            index += 2
        }
        return sum / count
    }
}
