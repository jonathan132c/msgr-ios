@testable import MsgrAppShell
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.2-IOS: account behaviour follows the device type — only an iPad is `.pad`, so only an iPad's unregistered
/// launch is the link screen (registration and restore unreachable) and only an iPad's sidebar carries the
/// linked-device footer; every other device, the iPhone Duo included, registers exactly as before.
@MainActor
final class AccountModeTests: XCTestCase {
    func testOnlyAnIPadIsALinkedDevice() {
        XCTAssertEqual(AccountMode.resolve(isPad: true), .pad)
        XCTAssertEqual(AccountMode.resolve(isPad: false), .phone)
        XCTAssertEqual(AccountMode.current, .phone, "the macOS test host is never an iPad")
    }

    func testAnIPadLinksAndAPhoneRegisters() {
        XCTAssertEqual(UnregisteredEntry.destination(for: .pad), .deviceLink)
        XCTAssertEqual(UnregisteredEntry.destination(for: .phone), .registration)
    }

    func testOnlyAnIPadDrawsTheLinkedDeviceFooter() {
        XCTAssertTrue(SidebarStyle.showsLinkedFooter(for: .pad))
        XCTAssertFalse(SidebarStyle.showsLinkedFooter(for: .phone), "an unfolded iPhone Duo is not a linked device")
        XCTAssertEqual(SidebarStyle.linkedFooter, "This iPad is a linked device. Messages are end-to-end encrypted.")
        XCTAssertEqual(SidebarStyle.footerInk, MsgrColor.muted)
        XCTAssertEqual(SidebarStyle.footerIconSize, 16)
    }

    /// The link screen's values are the artboard's geometry over current tokens (the lime hexes are retired).
    func testTheLinkScreenStyleMapsToTokens() {
        XCTAssertEqual(DeviceLinkStyle.cardFill, MsgrColor.accentFade)
        XCTAssertEqual(DeviceLinkStyle.cardInk, MsgrColor.onAccent)
        XCTAssertEqual(DeviceLinkStyle.stepBadgeFill, MsgrColor.accentSoft)
        XCTAssertEqual(DeviceLinkStyle.stepBadgeInk, MsgrColor.accent)
        XCTAssertEqual(DeviceLinkStyle.noteBorder, MsgrColor.border)
        XCTAssertEqual(DeviceLinkStyle.bodyInk, MsgrColor.muted)
        XCTAssertEqual(DeviceLinkStyle.stepBadgeSize, 36)
        XCTAssertEqual(DeviceLinkStyle.qrMaxSize, 280)
        XCTAssertEqual(DeviceLinkStyle.cardPadding, 32)
        XCTAssertGreaterThanOrEqual(DeviceLinkStyle.buttonHeight, 44, "Show a new code meets the 44 pt target")
    }

    /// The link QR keeps the normal polarity in BOTH appearances — dark modules on a light plate — because the
    /// Android producer's ZXing scanner has no inverted-luminance pass; an adaptive pair inverted it in light mode.
    func testTheLinkQRIsDarkModulesOnALightPlateInBothAppearances() {
        XCTAssertEqual(DeviceLinkStyle.qrTile, MsgrColor.deviceLinkQRPlate)
        XCTAssertEqual(DeviceLinkStyle.qrModules, MsgrColor.deviceLinkQRModules)
        for scheme in [ColorScheme.light, .dark] {
            let plate = Self.luminance(DeviceLinkStyle.qrTile, scheme)
            let modules = Self.luminance(DeviceLinkStyle.qrModules, scheme)
            XCTAssertGreaterThan(plate, 0.9, "plate is light in \(scheme)")
            XCTAssertLessThan(modules, 0.1, "modules are dark in \(scheme)")
        }
    }

    private static func luminance(_ color: Color, _ scheme: ColorScheme) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let resolved = color.resolve(in: environment)
        return 0.2126 * Double(resolved.linearRed) + 0.7152 * Double(resolved.linearGreen)
            + 0.0722 * Double(resolved.linearBlue)
    }
}
