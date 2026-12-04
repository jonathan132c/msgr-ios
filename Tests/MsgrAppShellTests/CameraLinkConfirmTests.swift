import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCameraFeature
import MsgrCore
import MsgrSettingsFeature
import XCTest

/// MSGR-31.12-IOS AC2: a desktop link code scanned by the camera never links by itself. The real production path —
/// `CameraQRActions` → `LinkedDevicesModel.scanned` → `confirmLink` → `LiveDeviceLinking` → MsgrProtocol's
/// `DeviceLinker` — runs over a registered device's real stores and a stubbed relay: zero `PUT /provisioning/{address}`
/// before Link this device is confirmed, exactly one after.
@MainActor
final class CameraLinkConfirmTests: XCTestCase {
    private static let address = "abc"
    private static let provisioning = "PUT /v1/provisioning/\(address)"
    private static let code = LinkingQRPayload.text(
        address: address, publicKey: Data([LinkingQRPayload.publicKeyType] + Array(repeating: 0x7B, count: 32))
    )

    private var fixture: ShellFixture?

    override func setUpWithError() throws {
        fixture = try ShellFixture()
    }

    override func tearDown() {
        fixture?.remove()
    }

    private func actions(_ fixture: ShellFixture) -> CameraQRActions {
        let client = fixture.server.client
        let linking = LiveDeviceLinking(database: fixture.launch, keychain: fixture.keychain, client: client)
        return CameraQRDoubles.actions(makeLinkedDevices: {
            LinkedDevicesModel(listing: ClientDeviceList(client: client), linking: linking, sleep: { _ in })
        })
    }

    private func stubRelay(_ fixture: ShellFixture) {
        fixture.server.on("POST /v1/devices/link-code", .json(200, #"{"linkCode":"L"}"#))
        fixture.server.on(Self.provisioning, RouteResponse(status: 204, body: Data()))
        fixture.server.on(
            "GET /v1/devices",
            .json(200, #"{"devices":[{"deviceId":1,"name":null,"created":1,"lastSeen":2}]}"#)
        )
    }

    /// Tapping the chip raises the confirm sheet and sends NOTHING; Link this device sends exactly one envelope.
    func testNoProvisioningRequestUntilLinkThisDeviceIsConfirmed() async throws {
        let fixture = try XCTUnwrap(fixture)
        stubRelay(fixture)
        let actions = actions(fixture)
        let chip = await actions.classifier.chip(for: Self.code)
        XCTAssertEqual(chip.kind, .deviceLink)
        XCTAssertEqual(chip.label, "Link this desktop")

        let destination = await actions.destination(for: chip)

        guard case let .linkDevice(model)? = destination else {
            return XCTFail("the chip did not open the link confirmation: \(String(describing: destination))")
        }
        XCTAssertNotNil(model.pendingLink, "the confirm sheet is not up")
        XCTAssertEqual(model.pendingLink?.address, Self.address)
        XCTAssertEqual(fixture.server.requests(Self.provisioning).count, 0, "a provisioning request before confirm")
        XCTAssertEqual(fixture.server.requests.count, 0, "the chip's tap reached the server")

        await model.confirmLink()

        XCTAssertEqual(fixture.server.requests(Self.provisioning).count, 1, "not exactly one provisioning request")
    }

    /// A planted code: decoded, chip shown, even tapped and the sheet cancelled — nothing ever reaches the relay.
    func testAPlantedCodeCannotLinkSilently() async throws {
        let fixture = try XCTUnwrap(fixture)
        stubRelay(fixture)
        let actions = actions(fixture)

        let chip = await actions.classifier.chip(for: Self.code)
        let destination = await actions.destination(for: chip)
        guard case let .linkDevice(model)? = destination else {
            return XCTFail("the chip did not open the link confirmation")
        }
        model.cancelLink()
        await model.confirmLink()

        XCTAssertNil(model.pendingLink)
        XCTAssertEqual(fixture.server.requests.count, 0, "a cancelled confirmation reached the server")
    }
}
