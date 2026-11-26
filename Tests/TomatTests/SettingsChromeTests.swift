import AppKit
import XCTest
@testable import Tomat

/// Settings follows macOS Appearance. These map that choice; they don't read the timer theme.
final class SettingsChromeTests: XCTestCase {
    func testInterfaceNameFollowsDarkAndContrast() {
        XCTAssertEqual(SettingsChrome.interfaceName(dark: true, increaseContrast: false), .darkAqua)
        XCTAssertEqual(SettingsChrome.interfaceName(dark: false, increaseContrast: false), .aqua)
        XCTAssertEqual(SettingsChrome.interfaceName(dark: true, increaseContrast: true), .accessibilityHighContrastDarkAqua)
        XCTAssertEqual(SettingsChrome.interfaceName(dark: false, increaseContrast: true), .accessibilityHighContrastAqua)
    }

    func testColorSchemeIgnoresContrast() {
        XCTAssertEqual(SettingsChrome.colorScheme(interface: .darkAqua), .dark)
        XCTAssertEqual(SettingsChrome.colorScheme(interface: .accessibilityHighContrastDarkAqua), .dark)
        XCTAssertEqual(SettingsChrome.colorScheme(interface: .aqua), .light)
        XCTAssertEqual(SettingsChrome.colorScheme(interface: .accessibilityHighContrastAqua), .light)
    }

    func testCollapsedSettingsWindowIsGivenAVisibleSize() {
        let place = SettingsWindowSize.placement(current: .zero, mainHeight: 545)
        XCTAssertEqual(place.size, CGSize(width: 480, height: 545))
        XCTAssertTrue(place.recenter)
        let tiny = SettingsWindowSize.placement(current: CGSize(width: 50, height: 50), mainHeight: 545)
        XCTAssertTrue(tiny.recenter)
        XCTAssertEqual(tiny.size, CGSize(width: 480, height: 545))
    }

    func testVisibleSettingsWindowKeepsItsWidthAndMatchesTheMainHeight() {
        let place = SettingsWindowSize.placement(current: CGSize(width: 480, height: 392), mainHeight: 545)
        XCTAssertEqual(place.size, CGSize(width: 480, height: 545))
        XCTAssertFalse(place.recenter)
    }

    func testShortMainWindowStillMeetsTheMinimumHeight() {
        let place = SettingsWindowSize.placement(current: CGSize(width: 480, height: 400), mainHeight: 100)
        XCTAssertEqual(place.size.height, SettingsWindowSize.minimumHeight)
        XCTAssertFalse(place.recenter)
    }

    func testNamedAppearancesReportTheSameInterface() {
        for name: NSAppearance.Name in [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = NSAppearance(named: name)!
            let resolved = SettingsChrome.resolvedName(of: appearance)
            // macOS 26 keeps the high-contrast names as Aqua / Dark Aqua on the object.
            let base: NSAppearance.Name = (name == .darkAqua || name == .accessibilityHighContrastDarkAqua) ? .darkAqua : .aqua
            XCTAssertTrue(
                resolved == name || resolved == base,
                "\(name.rawValue) resolved \(resolved?.rawValue ?? "nil")"
            )
            XCTAssertEqual(SettingsChrome.isDark(appearance), SettingsChrome.colorScheme(interface: name) == .dark, name.rawValue)
        }
    }
}
