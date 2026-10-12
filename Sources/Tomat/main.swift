import AppKit

// Plain AppKit entry point: Tomat is a menu bar item that toggles a regular window,
// which SwiftUI's MenuBarExtra can't do (it only offers a popover or a menu).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // no Dock icon
    app.run()
}
