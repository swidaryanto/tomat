import CoreGraphics

/// One corner of the genie triangle strip. `u` runs left to right across the window image.
/// `v` is 0 at the top of that image and 1 at the bottom, matching a top-row-first texture.
struct GenieVertex: Equatable {
    var x: CGFloat
    var y: CGFloat
    var u: CGFloat
    var v: CGFloat
}

/// Pure genie mesh. Screen space, y up. The tab sits to the right of the window: `nearX` is the
/// window's right edge and the slide moves columns toward `tab.minX`.
enum GenieMesh {
    /// 64 columns, or 128 when the window is wider than 800pt.
    static func columnCount(forWindowWidth width: CGFloat) -> Int {
        width > 800 ? 128 : 64
    }

    /// Triangle strip, bottom vertex then top vertex at each column edge. Shared vertices, so
    /// `columns` quads are `(columns + 1) * 2` vertices.
    static func vertices(window: CGRect, tab: CGRect, t: CGFloat, columns: Int? = nil) -> [GenieVertex] {
        let count = max(columns ?? columnCount(forWindowWidth: window.width), 1)
        let n = CGFloat(count)
        let progress = clamp(t, 0, 1)
        if progress <= 0 {
            return flat(rect: window, columns: count)
        }

        let gap = tab.minX - window.maxX
        let funnel = min(CGFloat(600), window.width * CGFloat(1.5))
        let preTotal = gap > window.width * CGFloat(2.5) ? max(CGFloat(0), gap - funnel) : CGFloat(0)
        let pre = easeInCubic(progress) * preTotal
        let slide = easeInCubic(clamp((progress - CGFloat(0.25)) / CGFloat(0.75), 0, 1))
        // `+ tab.width` carries the window past its own right edge into the tab, so t = 1
        // takes the compress branch instead of staying a flat rect beside the tab.
        let travel = slide * (tab.minX - (window.minX + pre) + tab.width)
        let nearX = window.maxX + pre
        let bend = smoothstep(clamp(progress / CGFloat(0.45), 0, 1))
        let top0 = window.maxY
        let bot0 = window.minY
        let tabTop = tab.maxY
        let tabBot = tab.minY
        let bentTop = lerp(top0, tabTop, bend)
        let bentBot = lerp(bot0, tabBot, bend)
        let depth = max(tab.width, CGFloat(0.001))
        let maxHeight = window.height * CGFloat(1.5)
        let maxWidth = (window.width / n) * CGFloat(1.5)

        var edges: [(x: CGFloat, top: CGFloat, bottom: CGFloat, u: CGFloat)] = []
        edges.reserveCapacity(count + 1)
        for index in 0...count {
            let u = CGFloat(index) / n
            var x = window.minX + u * window.width + pre + travel
            var top = top0
            var bottom = bot0
            if x <= nearX && x <= tab.minX {
                top = top0
                bottom = bot0
            } else if x <= tab.minX && nearX < tab.minX {
                top = bezierY(atX: x, from: nearX, fromY: top0, to: tab.minX, toY: bentTop)
                bottom = bezierY(atX: x, from: nearX, fromY: bot0, to: tab.minX, toY: bentBot)
            } else {
                let packed = tab.minX + (x - tab.minX) * depth / max(window.width, CGFloat(0.001))
                x = clamp(packed, tab.minX, tab.maxX)
                top = tabTop
                bottom = tabBot
            }
            if top - bottom > maxHeight {
                let mid = (top + bottom) / 2
                top = mid + maxHeight / 2
                bottom = mid - maxHeight / 2
            }
            if top < bottom {
                let swap = top
                top = bottom
                bottom = swap
            }
            edges.append((x, top, bottom, u))
        }
        // A column that jumps backward folds the strip into a white shard. Keep x monotonic,
        // and don't let one column stretch past 1.5× its share of the window.
        if maxWidth > 0 {
            for index in 1..<edges.count {
                if edges[index].x < edges[index - 1].x {
                    edges[index].x = edges[index - 1].x
                } else if edges[index].x > edges[index - 1].x + maxWidth {
                    edges[index].x = edges[index - 1].x + maxWidth
                }
            }
        }

        var result: [GenieVertex] = []
        result.reserveCapacity(edges.count * 2)
        for edge in edges {
            result.append(GenieVertex(x: edge.x, y: edge.bottom, u: edge.u, v: 1))
            result.append(GenieVertex(x: edge.x, y: edge.top, u: edge.u, v: 0))
        }
        return result
    }

    /// Frame gaps from a display link, in milliseconds.
    enum FrameStats {
        static let droppedThresholdMs = 25.0

        static func percentile(_ samples: [Double], _ p: Double) -> Double {
            guard !samples.isEmpty else { return .nan }
            let sorted = samples.sorted()
            let last = sorted.count - 1
            let rank = clampDouble(p, 0, 1) * Double(last)
            let low = Int(rank)
            let high = min(low + 1, last)
            let frac = rank - Double(low)
            return sorted[low] * (1 - frac) + sorted[high] * frac
        }

        static func droppedCount(_ samples: [Double]) -> Int {
            var count = 0
            for sample in samples where sample > droppedThresholdMs {
                count += 1
            }
            return count
        }

        private static func clampDouble(_ value: Double, _ low: Double, _ high: Double) -> Double {
            min(high, max(low, value))
        }
    }

    private static func flat(rect: CGRect, columns: Int) -> [GenieVertex] {
        let n = CGFloat(columns)
        var result: [GenieVertex] = []
        result.reserveCapacity((columns + 1) * 2)
        for index in 0...columns {
            let u = CGFloat(index) / n
            let x = rect.minX + u * rect.width
            result.append(GenieVertex(x: x, y: rect.minY, u: u, v: 1))
            result.append(GenieVertex(x: x, y: rect.maxY, u: u, v: 0))
        }
        return result
    }

    /// Cubic from `(from, fromY)` to `(to, toY)` with both controls on the midpoint x, so the
    /// curve leaves the window horizontally and arrives at the tab horizontally. Three Newton steps.
    private static func bezierY(atX x: CGFloat, from ax: CGFloat, fromY ay: CGFloat, to bx: CGFloat, toY by: CGFloat) -> CGFloat {
        let span = bx - ax
        if span <= CGFloat(0.0001) { return ay }
        let midX = (ax + bx) / 2
        var u = clamp((x - ax) / span, 0, 1)
        for _ in 0..<3 {
            let point = cubic(u, ax: ax, ay: ay, midX: midX, bx: bx, by: by)
            let slope = cubicSlopeX(u, ax: ax, midX: midX, bx: bx)
            if slope.magnitude < CGFloat(0.0000001) { break }
            u = clamp(u + (x - point.x) / slope, 0, 1)
        }
        return cubic(u, ax: ax, ay: ay, midX: midX, bx: bx, by: by).y
    }

    private static func cubic(_ u: CGFloat, ax: CGFloat, ay: CGFloat, midX: CGFloat, bx: CGFloat, by: CGFloat) -> (x: CGFloat, y: CGFloat) {
        let o = 1 - u
        let x = o * o * o * ax + 3 * o * o * u * midX + 3 * o * u * u * midX + u * u * u * bx
        let y = o * o * o * ay + 3 * o * o * u * ay + 3 * o * u * u * by + u * u * u * by
        return (x, y)
    }

    private static func cubicSlopeX(_ u: CGFloat, ax: CGFloat, midX: CGFloat, bx: CGFloat) -> CGFloat {
        // Both control points share midX, so the middle term of the cubic derivative is 0.
        let o = 1 - u
        return 3 * o * o * (midX - ax) + 3 * u * u * (bx - midX)
    }

    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let x = clamp(t, 0, 1)
        return x * x * (3 - 2 * x)
    }

    private static func easeInCubic(_ t: CGFloat) -> CGFloat {
        let x = clamp(t, 0, 1)
        return x * x * x
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(high, max(low, value))
    }
}
