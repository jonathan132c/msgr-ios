import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// AC6 (MSGR-4.8-IOS): setting the Registration lock PIN to 123456 over a real `MsgrClient` against the stubbed route
/// sends exactly `{"pin":"123456"}` in a `PUT /v1/accounts/registration-lock`, and the row then reads On; clearing
/// sends a `DELETE` and reads Off. The stored preferences never hold the PIN.
@MainActor
final class RegistrationLockRowTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    private func registrationLockRow(_ model: PrivacySettingsModel) -> PrivacyRow? {
        model.sections.flatMap(\.rows).first { $0.kind == .registrationLock }
    }

    func testSettingThePinSendsExactlyThePinAndTheRowReadsOn() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let store = InMemoryPreferences()
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: ClientRegistrationLock(client: client),
            appLock: nil
        )
        XCTAssertEqual(registrationLockRow(model)?.valueText, "Off")

        model.registrationLockTapped()
        model.pinEntry = "123456"
        model.pinConfirmation = "123456"
        let set = await model.submitPin()

        XCTAssertTrue(set)
        let requests = StubURLProtocol.requests(host: host)
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path(), "/v1/accounts/registration-lock")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(data: body, encoding: .utf8), #"{"pin":"123456"}"#)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: body) as? [String: String],
            ["pin": "123456"]
        )
        XCTAssertEqual(registrationLockRow(model)?.valueText, "On")
        XCTAssertFalse(model.isEditingPin)
        XCTAssertEqual(model.pinEntry, "")
        XCTAssertEqual(model.pinConfirmation, "")
        XCTAssertTrue(store.current.registrationLockOn)
        XCTAssertFalse(String(describing: store.saved).contains("123456"), "a saved preference carries the PIN")
    }

    func testAServerRefusalKeepsTheRowOff() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 500), credential: credential)
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: ClientRegistrationLock(client: client),
            appLock: nil
        )
        model.registrationLockTapped()
        model.pinEntry = "123456"
        model.pinConfirmation = "123456"

        let set = await model.submitPin()

        XCTAssertFalse(set)
        XCTAssertEqual(StubURLProtocol.requests(host: host).count, 1)
        XCTAssertEqual(registrationLockRow(model)?.valueText, "Off")
        XCTAssertEqual(model.failure, .couldNotSetPin)
    }

    func testMismatchedOrShortEntriesSendNothing() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: InMemoryPreferences(),
            registrationLock: ClientRegistrationLock(client: client),
            appLock: nil
        )
        for (entry, confirmation) in [("123456", "654321"), ("12345", "12345")] {
            model.beginPinEntry()
            model.pinEntry = entry
            model.pinConfirmation = confirmation
            let set = await model.submitPin()
            XCTAssertFalse(set)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty, "an invalid PIN reached the network")
        XCTAssertEqual(registrationLockRow(model)?.valueText, "Off")
    }

    func testClearingSendsADeleteAndTheRowReadsOff() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        var stored = PrivacyPreferences.defaults
        stored.registrationLockOn = true
        let store = InMemoryPreferences(stored)
        let model = PrivacySettingsModel(
            accountMode: .phone,
            store: store,
            registrationLock: ClientRegistrationLock(client: client),
            appLock: nil
        )
        XCTAssertEqual(registrationLockRow(model)?.valueText, "On")

        let cleared = await model.clearRegistrationLock()

        XCTAssertTrue(cleared)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path(), "/v1/accounts/registration-lock")
        XCTAssertEqual(registrationLockRow(model)?.valueText, "Off")
        XCTAssertFalse(store.current.registrationLockOn)
    }
}
