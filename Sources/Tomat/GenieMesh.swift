import CoreGraphics

/// One corner of the genie triangle strip. `u` runs left to right across the window image.
/// `v` is 0 at the top of that image and 1 at the bottom. The shader flips it on sample.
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

        // Same two phases as the dock genie. The bend eases out over t = 0...0.45 and starts
        // at the right edge (the far edge lags by up to 0.10). The slide eases in over a window
        // inside t = 0.3...1, and columns nearer the tab start and finish it sooner. The curve
        // is not gated on x, so the right side bows toward the tab before the body moves.
        var edges: [(x: CGFloat, top: CGFloat, bottom: CGFloat, u: CGFloat)] = []
        edges.reserveCapacity(count + 1)
        for index in 0...count {
            let u = CGFloat(index) / n
            let sample = edge(u: u, t: progress, window: window, tab: tab)
            edges.append((sample.x, sample.top, sample.bottom, u))
        }
        // A column that jumps backward folds the strip into a white shard. Keep x monotonic.
        for index in 1..<edges.count where edges[index].x < edges[index - 1].x {
            edges[index].x = edges[index - 1].x
        }

        var result: [GenieVertex] = []
        result.reserveCapacity(edges.count * 2)
        for edge in edges {
            result.append(GenieVertex(x: edge.x, y: edge.bottom, u: edge.u, v: 1))
            result.append(GenieVertex(x: edge.x, y: edge.top, u: edge.u, v: 0))
        }
        return result
    }

    /// CPU positions for one window, so a sheared PNG can be checked against the mesh.
    /// Each column is two vertices that share `x`: bottom (`v` = 1) then top (`v` = 0).
    static func dump(window: CGRect, tab: CGRect) -> String {
        var lines: [String] = []
        lines.append(String(format: "window %.2f %.2f %.2f %.2f", window.minX, window.minY, window.width, window.height))
        lines.append(String(format: "tab %.2f %.2f %.2f %.2f", tab.minX, tab.minY, tab.width, tab.height))
        lines.append("columns share x; u left to right; v 0 is the top")
        for t in [CGFloat(0), CGFloat(0.25), CGFloat(0.5), CGFloat(0.75), CGFloat(1)] {
            let vertices = self.vertices(window: window, tab: tab, t: t)
            lines.append(String(format: "t=%.2f count=%d", t, vertices.count))
            for (index, vertex) in vertices.enumerated() {
                lines.append(String(format: "%d x=%.3f y=%.3f u=%.4f v=%.4f", index, vertex.x, vertex.y, vertex.u, vertex.v))
            }
        }
        return lines.joined(separator: "\n") + "\n"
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

    /// One column edge. `u` is 0 at the far (left) edge and 1 next to the tab.
    private static func edge(u: CGFloat, t: CGFloat, window: CGRect, tab: CGRect) -> (x: CGFloat, top: CGFloat, bottom: CGFloat) {
        let uu = clamp(u, 0, 1)
        let srcX = window.minX + uu * window.width
        let dstX = tab.minX + uu * tab.width
        // A small horizontal pull. The bend necks the right edge; the slide does the travel.
        // Pulling 40% of the way to the tab during the bend turned the whole window into a wedge.
        let midX = lerp(srcX, dstX, smoothstep(uu) * CGFloat(0.15))
        let x = mix(u: uu, t: t, from: srcX, mid: midX, to: dstX)

        let bowed = smoothstep(uu)
        let midH = lerp(window.height, tab.height, bowed)
        let height = max(mix(u: uu, t: t, from: window.height, mid: midH, to: tab.height), CGFloat(0.5))
        let midY = lerp(window.midY, tab.midY, bowed)
        let y = mix(u: uu, t: t, from: window.midY, mid: midY, to: tab.midY)
        return (x, y + height / 2, y - height / 2)
    }

    /// Bend, then slide, with the two overlapping.
    private static func mix(u: CGFloat, t: CGFloat, from a: CGFloat, mid: CGFloat, to b: CGFloat) -> CGFloat {
        if t <= 0 { return a }
        if t >= 1 { return b }
        let bent = lerp(a, mid, bendAmount(u: u, t: t))
        return lerp(bent, b, slideAmount(u: u, t: t))
    }

    /// Ease-out over roughly t = 0...0.45. The far edge lags a little so the bend pours toward the tab.
    private static func bendAmount(u: CGFloat, t: CGFloat) -> CGFloat {
        let distance = CGFloat(1) - clamp(u, 0, 1)
        let start = distance * CGFloat(0.10)
        return easeOutBend(segment(t, from: start, to: CGFloat(0.45)))
    }

    /// Ease-in over a window inside t = 0.3...1. Near the tab the window is earlier and shorter.
    private static func slideAmount(u: CGFloat, t: CGFloat) -> CGFloat {
        let distance = CGFloat(1) - clamp(u, 0, 1)
        let start = CGFloat(0.30) + distance * CGFloat(0.12)
        let end = CGFloat(0.82) + distance * CGFloat(0.18)
        return easeInTravel(segment(t, from: start, to: end))
    }

    private static func segment(_ t: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        let span = end - start
        if span <= CGFloat(0.0001) { return t >= end ? 1 : 0 }
        if t <= start { return 0 }
        if t >= end { return 1 }
        return (t - start) / span
    }

    /// Bend eases out, but not the cubic that is already at 1 by t = 0.25.
    /// That curve made t = 0.25 and t = 0.75 the same wedge. Quadratic still starts immediately.
    private static func easeOutBend(_ x: CGFloat) -> CGFloat {
        let t = clamp(x, 0, 1)
        let remain = CGFloat(1) - t
        return CGFloat(1) - remain * remain
    }

    /// Slide into the tab: slow, then it accelerates. cubic-bezier(0.55, 0, 0.85, 0.35).
    private static func easeInTravel(_ x: CGFloat) -> CGFloat {
        unitBezier(x, x1: 0.55, y1: 0, x2: 0.85, y2: 0.35)
    }

    private static func unitBezier(_ x: CGFloat, x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat) -> CGFloat {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var t = x
        for _ in 0..<8 {
            let delta = bezier(t, c1: x1, c2: x2) - x
            if delta.magnitude < CGFloat(0.0001) { break }
            let slope = bezierSlope(t, c1: x1, c2: x2)
            if slope.magnitude < CGFloat(0.000001) { break }
            t = min(CGFloat(1), max(CGFloat(0), t - delta / slope))
        }
        if (bezier(t, c1: x1, c2: x2) - x).magnitude > CGFloat(0.001) {
            var lo = CGFloat(0)
            var hi = CGFloat(1)
            for _ in 0..<16 {
                let mid = (lo + hi) / 2
                if bezier(mid, c1: x1, c2: x2) < x { lo = mid } else { hi = mid }
            }
            t = (lo + hi) / 2
        }
        return bezier(t, c1: y1, c2: y2)
    }

    private static func bezier(_ t: CGFloat, c1: CGFloat, c2: CGFloat) -> CGFloat {
        let u = CGFloat(1) - t
        return (3 * u * u * t * c1) + (3 * u * t * t * c2) + (t * t * t)
    }

    private static func bezierSlope(_ t: CGFloat, c1: CGFloat, c2: CGFloat) -> CGFloat {
        let u = CGFloat(1) - t
        return (3 * u * u * c1) + (6 * u * t * (c2 - c1)) + (3 * t * t * (CGFloat(1) - c2))
    }

    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let x = clamp(t, 0, 1)
        return x * x * (3 - 2 * x)
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(high, max(low, value))
    }
}
