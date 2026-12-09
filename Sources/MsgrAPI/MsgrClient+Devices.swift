import Foundation

/// The linked-device routes (MSGR-7.3-IOS over MSGR-7.1-SERVER): the phone's are device-auth; the new device's
/// (`linkDevice`, `provisioningSocketRequest`, MSGR-32.2-IOS) are unauthenticated. Like every route here they never
/// log: a device id, the provisioning address, the link code and the sealed envelope are path segments, bodies or
/// ciphertext.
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

    /// `PUT /devices/link` (MSGR-32.2-IOS, the NEW device's side): spends the one-time link code from the provisioning
    /// envelope and answers `{aci, deviceId}`. Unauthenticated like the registration routes — the new device has no
    /// credential yet; the code is its proof. 409 `DEVICE_LIMIT`, 410 `LINK_CODE_USED` / `LINK_CODE_EXPIRED` and 404
    /// arrive as `.http(status:body:)` (their error envelopes match no device-list payload).
    func linkDevice(_ request: LinkDeviceRequest) async throws(MsgrAPIError) -> LinkDeviceResponse {
        try await send(.put, ["devices", "link"], auth: .none, body: request)
    }

    /// The upgrade request for the new device's provisioning socket (`WS /v1/provisioning/address`, MSGR-7.1-SERVER):
    /// unauthenticated, on `wss` (`ws` only for an `http` base URL, which only loopback tests use). Its first frame is
    /// the address, its second the phone's envelope.
    func provisioningSocketRequest() throws(MsgrAPIError) -> URLRequest {
        try Self.socketScheme(makeRequest(.get, ["provisioning", "address"], auth: .none))
    }

    /// `request` moved to the websocket scheme: `https` → `wss`, `http` → `ws`.
    internal static func socketScheme(_ request: URLRequest) throws(MsgrAPIError) -> URLRequest {
        var request = request
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw .transport(URLError(.badURL))
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        guard let socketURL = components.url else { throw .transport(URLError(.badURL)) }
        request.url = socketURL
        return request
    }
}
