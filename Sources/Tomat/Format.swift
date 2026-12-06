import Foundation

/// Countdown or overtime, rounded up to the next second so a fraction still left
/// does not read as zero. Under an hour this is `mm:ss`; from one hour, `h:mm:ss`.
func formatClock(_ seconds: TimeInterval) -> String {
    let total = Int(seconds.rounded(.up))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

/// A planned time box: `25m`, `1h`, or `1h 30m`.
func formatPlanned(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m)m" }
    return m == 0 ? "\(h)h" : "\(h)h \(m)m"
}
