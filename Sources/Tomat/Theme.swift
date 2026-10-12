import SwiftUI

/// A look for the timer "device" plus the popover around it.
/// Start from the dark or light base, then override what differs.
struct Theme: Identifiable {
    enum Layout: Equatable {
        case keys(KeyShape) // screen on top, row of keys below
        case radio          // digits + round buttons, speaker grille underneath
        case pocket         // LCD screen in a thick bezel, small keys bottom-right
        case amp            // portable-speaker look: controls on a top panel, digits on a metal grille
    }

    // rubber: soft raised keys with gaps (LED).
    enum KeyShape { case pill, round, small, rubber }
    enum Digits { case sans, dots, segments }

    let id: String
    let name: String
    let isDark: Bool
    var layout: Layout = .keys(.pill)
    var digits: Digits = .sans
    var grilleAlways = false

    // Popover around the device
    var panel: Color
    var ink: Color
    var inkDim: Color
    var chip: Color

    // Device
    var frame: Color
    var screen: Color
    var screenStroke: Color
    var bezel: CGFloat = 1
    var text: Color
    var label: Color
    var dim: Color
    var key: Color
    var keyHighlight: Color
    var keyIcon: Color
    var playFace: Color
    var playIcon: Color
    var alarm: Color

    private init(id: String, name: String, dark: Bool) {
        self.id = id
        self.name = name
        isDark = dark
        if dark {
            panel = Color(white: 0.11); ink = Color(white: 0.9); inkDim = Color(white: 0.55); chip = .white.opacity(0.08)
            frame = .black; screen = Color(white: 0.04); screenStroke = Color(white: 0.105)
            text = Color(white: 0.88); label = Color(white: 0.72); dim = Color(white: 0.55)
            key = Color(white: 0.16); keyHighlight = .white.opacity(0.07); keyIcon = Color(white: 0.6)
            playFace = Color(white: 0.16); playIcon = Color(red: 0.98, green: 0.78, blue: 0.16)
            alarm = Color(red: 0.76, green: 0.42, blue: 0.26)
        } else {
            panel = Color(white: 0.96); ink = Color(white: 0.12); inkDim = Color(white: 0.45); chip = .black.opacity(0.06)
            frame = Color(white: 0.80); screen = Color(red: 0.92, green: 0.92, blue: 0.90); screenStroke = Color(white: 0.72)
            text = Color(white: 0.12); label = Color(white: 0.35); dim = Color(white: 0.42)
            key = Color(white: 0.92); keyHighlight = .white.opacity(0.7); keyIcon = Color(white: 0.35)
            playFace = Color(red: 0.89, green: 0.79, blue: 0.38); playIcon = Color(red: 0.36, green: 0.24, blue: 0.05)
            alarm = Color(red: 0.84, green: 0.48, blue: 0.30)
        }
    }

    static let all: [Theme] = [midnight, console, consoleLight, led, radio, pocket]

    static func named(_ id: String) -> Theme { all.first { $0.id == id } ?? midnight }

    /// Retro portable speaker: textured black body, metal grille, brass knob.
    static let midnight: Theme = {
        var t = Theme(id: "midnight", name: "Midnight", dark: true)
        t.layout = .amp
        t.panel = Color(white: 0.1)
        t.frame = Color(white: 0.075)          // the black textured body
        t.text = Color(white: 0.97)            // white digits on the grille
        t.label = Color(white: 0.85)
        t.dim = Color(white: 0.6)
        t.playFace = Color(red: 0.83, green: 0.66, blue: 0.36)   // brass
        t.playIcon = Color(red: 0.27, green: 0.18, blue: 0.06)
        t.alarm = Color(red: 0.86, green: 0.14, blue: 0.12)      // red tab
        return t
    }()

    /// Cool graphite device, thick screen bezel, pill keys, white digits, tomato play key.
    /// (id stays "console" so saved settings keep working.)
    static let console: Theme = {
        var t = Theme(id: "console", name: "Graphite", dark: true)
        t.layout = .keys(.pill)
        t.panel = Color(white: 0.13)
        t.frame = Color(red: 0.17, green: 0.18, blue: 0.20)
        t.screen = Color(red: 0.10, green: 0.11, blue: 0.13)
        t.screenStroke = Color(white: 0.07)
        t.bezel = 5
        t.text = Color(white: 0.95)
        t.label = Color(white: 0.7)
        t.key = Color(red: 0.12, green: 0.13, blue: 0.15)
        t.keyIcon = Color(white: 0.9)
        t.playFace = Color(red: 0.90, green: 0.27, blue: 0.20)
        t.playIcon = .white
        return t
    }()

    /// Graphite in white with a blue-grey screen.
    static let consoleLight: Theme = {
        var t = Theme(id: "consoleLight", name: "Graphite Light", dark: false)
        t.layout = .keys(.pill)
        t.frame = Color(white: 0.985)
        t.screen = Color(red: 0.80, green: 0.83, blue: 0.86)
        t.screenStroke = Color(red: 0.63, green: 0.66, blue: 0.69)
        t.bezel = 5
        t.text = Color(white: 0.06)
        t.label = Color(white: 0.15)
        t.key = Color(white: 0.93)
        t.keyHighlight = .white
        t.keyIcon = Color(white: 0.25)
        t.playFace = Color(red: 0.90, green: 0.27, blue: 0.20)
        t.playIcon = .white
        return t
    }()

    /// Dot-matrix digits, rubber keys, an orange speaker grille that's always there.
    static let led: Theme = {
        var t = Theme(id: "led", name: "LED", dark: true)
        t.layout = .keys(.rubber)
        t.digits = .dots
        t.grilleAlways = true
        t.frame = Color(white: 0.09)
        t.key = Color(white: 0.2)
        t.playFace = Color(white: 0.2)
        t.playIcon = Color(white: 0.75)
        return t
    }()

    /// Cream radio: big digits left, round buttons right, speaker holes underneath.
    static let radio: Theme = {
        var t = Theme(id: "radio", name: "Radio", dark: false)
        t.layout = .radio
        t.frame = .white
        t.screen = Color(red: 0.91, green: 0.91, blue: 0.89)
        t.screenStroke = Color(white: 0.82)
        t.text = Color(white: 0.2)
        t.label = Color(white: 0.3)
        t.key = Color(white: 0.9)
        t.keyIcon = Color(white: 0.5)
        t.playFace = Color(red: 0.90, green: 0.78, blue: 0.28)
        return t
    }()

    /// Handheld game console: grey LCD with 7-segment digits, little purple keys.
    static let pocket: Theme = {
        var t = Theme(id: "pocket", name: "Pocket", dark: false)
        t.layout = .pocket
        t.digits = .segments
        t.frame = Color(white: 0.975)
        t.screen = Color(red: 0.84, green: 0.86, blue: 0.88)
        t.screenStroke = Color(red: 0.66, green: 0.68, blue: 0.71)
        t.bezel = 6
        t.text = Color(white: 0.1)
        t.label = Color(white: 0.25)
        t.dim = Color(white: 0.4)
        t.key = Color(red: 0.72, green: 0.69, blue: 0.93)
        t.keyHighlight = .white.opacity(0.5)
        t.keyIcon = Color(red: 0.30, green: 0.25, blue: 0.62)
        t.playFace = Color(red: 0.42, green: 0.36, blue: 0.86)
        t.playIcon = .white
        return t
    }()
}

