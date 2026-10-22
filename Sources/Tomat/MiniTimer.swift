import SwiftUI
import Observation

/// Window facts the SwiftUI side needs but only AppKit knows.
@MainActor
@Observable
final class WindowState {
    static let shared = WindowState()
    /// Timer view shrunk below the full device: show the compact "tuck it in the corner" strip.
    var isMini = false
    /// Side tab (and snapshots) pin the window to a layout. Views read this so the list appears
    /// immediately instead of staying on the mini strip.
    var forcedLayout: WindowLayout?
}
