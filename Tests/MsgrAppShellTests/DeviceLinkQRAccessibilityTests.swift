import AppKit
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrRegistration
import SwiftUI
import XCTest

/// MSGR-11.239-IOS: the QR plate is an image for VoiceOver ("Linking code, image") ONLY while a code is drawn. Before
/// one is up (connecting) and after it is gone (a failure) the plate is an empty tile, so it is hidden from the
/// accessibility tree and the status / error line speaks instead. Reads the production `DeviceLinkView` through its
/// hosted AppKit accessibility tree (the BadgeSnapshot technique); the iPad simulator pass is IPadLinkUITests.
@MainActor
final class DeviceLinkQRAccessibilityTests: XCTestCase {
    private struct Node {
        let label: String?
        let role: NSAccessibility.Role?
    }

    private static let never: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3600))
    }

    private func model(_ connector: FakeProvisioningConnector) -> DeviceLinkModel {
        DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: NeverExchange(), sleep: Self.never
        ) { _ in }
    }

    private struct NeverExchange: DeviceLinkExchanging {
        func link(_: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
            throw .network
        }
    }

    /// Hosts the production view over `model`, waits (bounded) for the card to exist, then reads the QR plate's node
    /// by its identifier: nil when the tree has none. `expectingPlate` makes the wait also cover the plate.
    private func plate(of model: DeviceLinkModel, expectingPlate: Bool) async throws -> Node? {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let size = CGSize(width: 1000, height: 900)
        let host = NSHostingView(rootView: DeviceLinkView(model: model).frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func find(_ id: String) -> Node? {
            host.layoutSubtreeIfNeeded()
            var nodes: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            while let node = nodes.popLast() {
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                if node.accessibilityIdentifier?() == id {
                    return Node(label: node.accessibilityLabel?(), role: node.accessibilityRole?())
                }
                nodes += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return nil
        }
        _ = try await eventually("the link card is in the accessibility tree") { find("device-link-card") }
        guard expectingPlate else { return find("device-link-qr") }
        return try await eventually("the QR plate is in the accessibility tree") { find("device-link-qr") }
    }

    private func assertNoImage(_ node: Node?, _ state: String, line: UInt = #line) {
        XCTAssertNotEqual(node?.label, DeviceLinkPresenter.qrLabel, "\(state): no 'Linking code' label", line: line)
        XCTAssertNotEqual(node?.role, .image, "\(state): no image role", line: line)
    }

    func testAnUnstartedLinkScreenHasNoLinkingCodeImage() async throws {
        let model = model(FakeProvisioningConnector())
        let node = try await plate(of: model, expectingPlate: false)
        XCTAssertEqual(model.state, .connecting)
        assertNoImage(node, "connecting")
    }

    func testANetworkFailureHasNoLinkingCodeImage() async throws {
        let connector = FakeProvisioningConnector()
        connector.failure = .network
        let model = model(connector)
        model.start()
        await awaitLinkState("network") { model.state == .failed(.network) }

        let node = try await plate(of: model, expectingPlate: false)
        assertNoImage(node, "failed(network)")
    }

    func testAnExpiredCodeHasNoLinkingCodeImage() async throws {
        let connector = FakeProvisioningConnector()
        let model = model(connector)
        model.start()
        await awaitLinkState("the QR shows") { DeviceLinkTestSupport.code(model) != nil }
        try XCTUnwrap(connector.channels.first).complete(.failure(.expired))
        await awaitLinkState("expired") { model.state == .failed(.expired) }

        let node = try await plate(of: model, expectingPlate: false)
        assertNoImage(node, "failed(expired)")
    }

    func testAShowingCodeIsALabelledImage() async throws {
        let connector = FakeProvisioningConnector()
        let model = model(connector)
        model.start()
        await awaitLinkState("the QR shows") { DeviceLinkTestSupport.code(model) != nil }

        let node = try await plate(of: model, expectingPlate: true)

        XCTAssertEqual(node?.label, DeviceLinkPresenter.qrLabel)
        XCTAssertEqual(node?.role, .image)
    }
}
