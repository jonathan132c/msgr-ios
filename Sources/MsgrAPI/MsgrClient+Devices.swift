import Foundation

/// The linked-device routes (MSGR-7.3-IOS over MSGR-7.1-SERVER), all device-auth. Like every route here they never
/// log: a device id, the provisioning address and the sealed envelope are path segments or ciphertext.
public extension MsgrClient {
    /// `GET /devices` (primary only): every device of the account, this one included.
    func listDevices() async throws(MsgrAPIError) -> LinkedDeviceList {
        try await send(.get, ["devices"], auth: .device)
    }

    /// `DELETE /devices/{deviceId}`: unlinks one linked device (204). The primary cannot be unlinked (403).
    func unlinkDevice(id deviceId: Int) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["devices", String(deviceId)], auth: .device)
    }

    /// `POST /devices/link-code` (primary only): a one-time code for the new device.
    func createLinkCode() async throws(MsgrAPIError) -> LinkCodeResponse {
        try await send(.post, ["devices", "link-code"], auth: .device, body: EmptyBody())
    }

    /// `PUT /provisioning/{address}`: relays one provisioning envelope to the new device's waiting socket (204; 404
    /// when nothing waits there). A body over `ProvisioningEnvelopeBody.maxEncodedSize` is refused here, before any
    /// request, as the server would with 413. The address is one escaped path segment and is never logged.
    func sendProvisioningEnvelope(
        _ envelope: ProvisioningEnvelopeBody,
        to address: String
    ) async throws(MsgrAPIError) {
        let body: Data
        do {
            body = try MsgrWire.makeEncoder().encode(envelope)
        } catch {
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        guard body.count <= ProvisioningEnvelopeBody.maxEncodedSize else {
            throw .http(status: 413, body: Data())
        }
        let _: EmptyBody = try await perform(makeRequest(.put, ["provisioning", address], auth: .device, body: body))
    }
}
