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

    func testNamedAppearancesReportTheSameInterface() {
        for name: NSAppearance.Name in [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = NSAppearance(named: name)!
            XCTAssertEqual(SettingsChrome.resolvedName(of: appearance), name, name.rawValue)
            XCTAssertEqual(SettingsChrome.isDark(appearance), SettingsChrome.colorScheme(interface: name) == .dark, name.rawValue)
        }
    }
}
