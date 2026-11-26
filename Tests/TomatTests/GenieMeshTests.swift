import CoreGraphics
import XCTest
@testable import Tomat

/// The genie mesh is pure geometry. These cases are the ones the Mac self-test also asks of the animator.
final class GenieMeshTests: XCTestCase {
    private let tab = CGRect(x: 1410, y: 420, width: 30, height: 60)

    func testColumnCountTracksPixels() {
        // Default scale is 2, so a 480pt window is 960 columns: one per Retina pixel.
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 480), 960)
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 200), 512)
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 800), GenieMesh.maxColumns)
        XCTAssertEqual(GenieMesh.columnCount(forWindowWidth: 100, scale: 1), 512)
    }

    func testSampleUPacksTowardTheTab() {
        let columns = 64
        let first = GenieMesh.sampleU(column: 1, columns: columns) - GenieMesh.sampleU(column: 0, columns: columns)
        let last = GenieMesh.sampleU(column: columns, columns: columns) - GenieMesh.sampleU(column: columns - 1, columns: columns)
        XCTAssertEqual(GenieMesh.sampleU(column: 0, columns: columns), 0, accuracy: 0.0001)
        XCTAssertEqual(GenieMesh.sampleU(column: columns, columns: columns), 1, accuracy: 0.0001)
        XCTAssertGreaterThan(first, last * 4)
    }

    func testRestPoseIsTheWindow() {
        let window = CGRect(x: 40, y: 520, width: 480, height: 300)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        let rows = GenieMesh.rowCount
        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0)
        XCTAssertGreaterThanOrEqual(rows, 64)
        XCTAssertGreaterThanOrEqual(columns, 64)
        XCTAssertEqual(vertices.count, (columns + 1) * (rows + 1))
        for column in 0...columns {
            let u = GenieMesh.sampleU(column: column, columns: columns)
            for row in 0...rows {
                let v = CGFloat(row) / CGFloat(rows)
                let vertex = vertices[GenieMesh.index(row: row, column: column, columns: columns)]
                XCTAssertEqual(vertex.x, window.minX + u * window.width, accuracy: 0.001)
                XCTAssertEqual(vertex.y, window.maxY - v * window.height, accuracy: 0.001)
                XCTAssertEqual(vertex.u, u, accuracy: 0.0001)
                XCTAssertEqual(vertex.v, v, accuracy: 0.0001)
            }
        }
    }

    func testRestPoseStaysTheWindowWhenItOverlapsTheTab() {
        let window = CGRect(x: 1300, y: 400, width: 200, height: 250)
        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        let rows = GenieMesh.rowCount
        for column in 0...columns {
            let u = GenieMesh.sampleU(column: column, columns: columns)
            let bottom = vertices[GenieMesh.index(row: rows, column: column, columns: columns)]
            let top = vertices[GenieMesh.index(row: 0, column: column, columns: columns)]
            XCTAssertEqual(bottom.x, window.minX + u * window.width, accuracy: 0.001)
            XCTAssertEqual(bottom.y, window.minY, accuracy: 0.001)
            XCTAssertEqual(top.y, window.maxY, accuracy: 0.001)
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
        let rows = GenieMesh.rowCount
        for window in windows {
            let columns = GenieMesh.columnCount(forWindowWidth: window.width)
            for step in 0...20 {
                let t = CGFloat(step) / 20
                let vertices = GenieMesh.vertices(window: window, tab: tab, t: t)
                XCTAssertEqual(vertices.count, (columns + 1) * (rows + 1))
                for column in 0...columns {
                    var previousY = CGFloat.greatestFiniteMagnitude
                    var sharedX: CGFloat?
                    for row in 0...rows {
                        let vertex = vertices[GenieMesh.index(row: row, column: column, columns: columns)]
                        if let sharedX {
                            XCTAssertEqual(vertex.x, sharedX, accuracy: 0.001, "t \(t) \(window)")
                        }
                        sharedX = vertex.x
                        XCTAssertLessThanOrEqual(vertex.y, previousY + 0.001, "t \(t) \(window)")
                        previousY = vertex.y
                    }
                }
                for row in 0...rows {
                    var previousX = -CGFloat.greatestFiniteMagnitude
                    for column in 0...columns {
                        let vertex = vertices[GenieMesh.index(row: row, column: column, columns: columns)]
                        XCTAssertGreaterThanOrEqual(vertex.x, previousX - 0.001, "t \(t) \(window)")
                        previousX = vertex.x
                    }
                }
            }
        }
    }

    func testRightSideBendsEarly() {
        let window = CGRect(x: 40, y: 520, width: 480, height: 300)
        let columns = GenieMesh.columnCount(forWindowWidth: window.width)
        let rows = GenieMesh.rowCount
        // t ≈ 0.05: the right edge has started toward the tab. The left edge is still the window.
        let early = GenieMesh.vertices(window: window, tab: tab, t: 0.05)
        let earlyLeftTop = early[GenieMesh.index(row: 0, column: 0, columns: columns)]
        let earlyLeftBottom = early[GenieMesh.index(row: rows, column: 0, columns: columns)]
        let earlyRightTop = early[GenieMesh.index(row: 0, column: columns, columns: columns)]
        let earlyRightBottom = early[GenieMesh.index(row: rows, column: columns, columns: columns)]
        XCTAssertEqual(earlyLeftTop.y - earlyLeftBottom.y, window.height, accuracy: 1)
        XCTAssertEqual(earlyLeftBottom.x, window.minX, accuracy: 1)
        XCTAssertLessThan(earlyRightTop.y - earlyRightBottom.y, window.height * 0.85)
        XCTAssertGreaterThan(earlyRightBottom.x, window.maxX + 20)

        let vertices = GenieMesh.vertices(window: window, tab: tab, t: 0.25)
        let leftTop = vertices[GenieMesh.index(row: 0, column: 0, columns: columns)]
        let leftBottom = vertices[GenieMesh.index(row: rows, column: 0, columns: columns)]
        let rightTop = vertices[GenieMesh.index(row: 0, column: columns, columns: columns)]
        let rightBottom = vertices[GenieMesh.index(row: rows, column: columns, columns: columns)]
        XCTAssertEqual(leftTop.y - leftBottom.y, window.height, accuracy: 1)
        XCTAssertLessThan(rightTop.y - rightBottom.y, window.height * 0.75)
        XCTAssertGreaterThan(rightBottom.x, window.maxX + 20)

        // Halfway: the right side is bowed, and the body has not yet jumped into the tab.
        let mid = GenieMesh.vertices(window: window, tab: tab, t: 0.5)
        let midLeft = mid[GenieMesh.index(row: rows, column: 0, columns: columns)]
        let midRightTop = mid[GenieMesh.index(row: 0, column: columns, columns: columns)]
        let midRightBottom = mid[GenieMesh.index(row: rows, column: columns, columns: columns)]
        XCTAssertLessThan(midRightTop.y - midRightBottom.y, window.height * 0.75)
        XCTAssertGreaterThan(midRightBottom.x, window.maxX + 20)
        XCTAssertLessThan(midRightBottom.x, tab.minX - 20)
        XCTAssertLessThan(midLeft.x, window.minX + window.width * 0.25)
        // Not a point yet, and the body has not moved. t = 0.75 must look different.
        XCTAssertGreaterThan(rightTop.y - rightBottom.y, window.height * 0.2)
        XCTAssertEqual(leftBottom.x, window.minX, accuracy: 1)
        let late = GenieMesh.vertices(window: window, tab: tab, t: 0.75)
        let lateBottom = late[GenieMesh.index(row: rows, column: 0, columns: columns)]
        let lateTop = late[GenieMesh.index(row: 0, column: 0, columns: columns)]
        XCTAssertGreaterThan(lateBottom.x, window.minX + 40)
        XCTAssertGreaterThan(lateTop.y - lateBottom.y, window.height * 0.5)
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
        // 25ms threshold: 30 and 40 both count, 10 and 20 do not.
        XCTAssertEqual(GenieMesh.FrameStats.droppedCount(samples), 2)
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
        for vertex in vertices {
            sum += vertex.x
        }
        return sum / CGFloat(vertices.count)
    }
}
