import AppKit
import Foundation
import MsgrCore
import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-7.3-IOS: the Linked devices screen hosted in an AppKit window on macOS, one model state at a time (the
/// simulator UI tests drive it end to end), and the Privacy row's count following `GET /devices`.
@MainActor
final class LinkedDevicesViewRenderTests: XCTestCase {
    private static let screen = CGSize(width: 390, height: 844)

    private func draw(_ model: LinkedDevicesModel, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let host = NSHostingView(
            rootView: LinkedDevicesView(
                model: model,
                onBack: {},
                now: { PrivacySettingsFixture.now },
                locale: Locale(identifier: "en_US_POSIX")
            )
            .environment(\.msgrBlockScreenshots, false)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.screen),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(
            host.bitmapImageRepForCachingDisplay(in: host.bounds),
            "the screen did not draw",
            file: file,
            line: line
        )
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, Self.screen, file: file, line: line)
        return try XCTUnwrap(bitmap.tiffRepresentation, file: file, line: line)
    }

    private func makeModel(_ devices: [LinkedDeviceInfo]) async -> LinkedDevicesModel {
        let service = PrivacySettingsFixture.DeviceService(devices: devices)
        let model = LinkedDevicesModel(listing: service, linking: service, sleep: { _ in })
        await model.load()
        return model
    }

    func testTheSameStateDrawsTheSamePixels() async throws {
        let first = await makeModel(PrivacySettingsFixture.devices)
        let second = await makeModel(PrivacySettingsFixture.devices)
        XCTAssertEqual(try draw(first), try draw(second))
    }

    func testTheFullAccountDrawsMoreThanThePhoneAlone() async throws {
        let phoneOnly = await makeModel(Array(PrivacySettingsFixture.devices.prefix(1)))
        let full = await makeModel(PrivacySettingsFixture.devices)
        XCTAssertNotEqual(
            try draw(full),
            try draw(phoneOnly),
            "the four linked rows and the limit copy changed nothing on screen"
        )
    }

    func testANoticeIsDrawnUnderTheHeader() async throws {
        let model = await makeModel(Array(PrivacySettingsFixture.devices.prefix(1)))
        let before = try draw(model)
        model.scanned("not a code")
        XCTAssertEqual(model.notice, .notALinkingCode)
        XCTAssertNotEqual(try draw(model), before, "the refusal was not drawn")
    }

    // MARK: - MSGR-32.8-IOS: Unlink this iPad

    private struct NoopThisDevice: ThisDeviceUnlinking {
        func unlinkThisDevice() async throws(ThisDeviceUnlinkError) {}
    }

    private func makeModel(
        _ devices: [LinkedDeviceInfo],
        thisDevice: (any ThisDeviceUnlinking)?
    ) async -> LinkedDevicesModel {
        let service = PrivacySettingsFixture.DeviceService(devices: devices)
        let model = LinkedDevicesModel(listing: service, linking: service, thisDevice: thisDevice, sleep: { _ in })
        await model.load()
        return model
    }

    /// The row is drawn only with the seam; without it the screen is exactly what it was (a phone's pixels).
    func testTheUnlinkThisIPadRowIsDrawnOnlyWithTheSeam() async throws {
        let phone = await makeModel(PrivacySettingsFixture.devices, thisDevice: nil)
        let samePhone = await makeModel(PrivacySettingsFixture.devices, thisDevice: nil)
        let pad = await makeModel(PrivacySettingsFixture.devices, thisDevice: NoopThisDevice())

        XCTAssertEqual(try draw(phone), try draw(samePhone), "a phone's screen is unchanged")
        XCTAssertNotEqual(try draw(pad), try draw(phone), "the Unlink this iPad row was not drawn")
        XCTAssertFalse(phone.offersUnlinkThisDevice)
        XCTAssertTrue(pad.offersUnlinkThisDevice)
    }

    /// While the confirmed unlink is in flight the footer shows a progress line (the disabled row looks the same).
    func testAnUnlinkInFlightDrawsItsProgressLine() async throws {
        let model = await makeModel(Array(PrivacySettingsFixture.devices.prefix(1)), thisDevice: NoopThisDevice())
        let idle = try draw(model)

        model.isUnlinkingThisDevice = true

        XCTAssertNotEqual(try draw(model), idle, "the unlink in flight drew nothing")
    }

    // MARK: - The Privacy row

    func testThePrivacyRowReadsTheDeviceCountFromGetDevices() async {
        let service = PrivacySettingsFixture.DeviceService()
        let privacy = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            deviceListing: service
        )
        XCTAssertEqual(Self.linkedRow(privacy)?.valueText, "None", "nothing known before GET /devices answered")

        await privacy.refreshLinkedDevices()

        XCTAssertEqual(Self.linkedRow(privacy)?.valueText, "5 of 5")
        XCTAssertEqual(Self.linkedRow(privacy)?.isInteractive, true)
        try? await service.unlink(deviceId: 3)
        await privacy.refreshLinkedDevices()
        XCTAssertEqual(Self.linkedRow(privacy)?.valueText, "4 of 5")
    }

    func testTheLinkedDevicesScreenKeepsThePrivacyRowInStep() async {
        let privacy = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: RecordingRegistrationLock(),
            appLock: nil,
            account: AccountSummary(username: "rowan.42", linkedDevices: nil, backupsOn: true)
        )
        let service = PrivacySettingsFixture.DeviceService()
        let model = LinkedDevicesModel(
            listing: service,
            linking: service,
            onCountChanged: { [weak privacy] count in privacy?.setLinkedDevices(count: count) }
        )

        await model.load()
        XCTAssertEqual(Self.linkedRow(privacy)?.valueText, "5 of 5")
        model.requestUnlink(deviceId: 4)
        await model.confirmUnlink()

        XCTAssertEqual(Self.linkedRow(privacy)?.valueText, "4 of 5")
        XCTAssertEqual(privacy.account.username, "rowan.42", "the other account facts are kept")
        XCTAssertTrue(privacy.account.backupsOn)
    }

    private static func linkedRow(_ privacy: PrivacySettingsModel) -> PrivacyRow? {
        privacy.sections.flatMap(\.rows).first { $0.kind == .linkedDevices }
    }
}
