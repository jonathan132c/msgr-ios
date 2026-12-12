import Foundation
import MsgrCore

/// The one HTTP client every msgr route call goes through: a `URLSession` wrapper over the `/v1` wire contract.
///
/// Invariants:
/// - Every device-auth route carries `Authorization: Basic base64("<aci>.<deviceId>:<password>")`; calling one
///   on a client built without a `DeviceCredential` throws `.missingCredential` and sends nothing. Routes the
///   contract marks `none` never carry the header, even when a credential is present.
/// - Requests with a JSON body carry `Content-Type: application/json`.
/// - Failures surface as `MsgrAPIError`, mapped from the status code (see that type).
/// - MSGR-32.8-IOS: a client built with a `CredentialRejectionSignal` fires it when a request that carried device
///   auth is answered 401 (and only then: never an unauthenticated route, 403 or a transport error). It still throws
///   `.unauthorized`; the signal is the owner's cue to verify, not a verdict.
/// - The client never logs: no request or response body, no `Authorization` header and no URL (whose path
///   segments can carry an aci) is written anywhere. There is deliberately no logging call in this module.
///
/// `baseURL` is the server root (`MSGR_BASE_URL`); the client appends `/v1/...` itself.
public struct MsgrClient: Sendable {
    public let baseURL: URL
    public let credential: DeviceCredential?
    private let session: URLSession
    private let credentialRejection: CredentialRejectionSignal?

    /// `credentialRejection` (MSGR-32.8-IOS) is told when a request that carried device auth is answered 401; nil
    /// (every existing construction) tells nobody.
    public init(
        baseURL: URL,
        credential: DeviceCredential? = nil,
        session: URLSession = .shared,
        credentialRejection: CredentialRejectionSignal? = nil
    ) {
        self.baseURL = baseURL
        self.credential = credential
        self.session = session
        self.credentialRejection = credentialRejection
    }

    // MARK: - Registration (no auth)

    /// `POST /registration/session`.
    public func createRegistrationSession(number: String) async throws(MsgrAPIError) -> RegistrationSession {
        try await send(
            .post,
            ["registration", "session"],
            auth: .none,
            body: RegistrationSessionRequest(number: number)
        )
    }

    /// `POST /registration/session/{id}/code`: asks the server to send a verification code.
    public func requestVerificationCode(sessionId: String, transport: String = "sms") async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(
            .post,
            ["registration", "session", sessionId, "code"],
            auth: .none,
            body: VerificationCodeRequest(transport: transport)
        )
    }

    /// `PUT /registration/session/{id}/verify`.
    public func verifyCode(sessionId: String, code: String) async throws(MsgrAPIError) -> VerifyCodeResponse {
        try await send(
            .put,
            ["registration", "session", sessionId, "verify"],
            auth: .none,
            body: VerifyCodeRequest(code: code)
        )
    }

    /// `POST /registration`. A locked number without (or with a wrong) PIN throws `.locked(timeRemaining:)`.
    public func register(_ request: RegistrationRequest) async throws(MsgrAPIError) -> RegistrationResponse {
        try await send(.post, ["registration"], auth: .none, body: request)
    }

    // MARK: - Keys (device auth)

    /// `PUT /keys`.
    public func uploadPreKeys(_ upload: PreKeyUpload) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["keys"], auth: .device, body: upload)
    }

    /// `GET /keys/count`.
    public func preKeyCount() async throws(MsgrAPIError) -> PreKeyCount {
        try await send(.get, ["keys", "count"], auth: .device)
    }

    /// `GET /keys/{aci}/{deviceId}`, or every device (`*`) when `deviceId` is nil.
    public func preKeyBundle(aci: String, deviceId: Int? = nil) async throws(MsgrAPIError) -> PreKeyBundle {
        try await send(.get, ["keys", aci, deviceId.map(String.init) ?? "*"], auth: .device)
    }

    // MARK: - Messages (device auth)

    /// `PUT /messages/{aci}`. A device-list mismatch throws `.mismatchedDevices` (409) or `.staleDevices` (410).
    public func sendMessages(to aci: String, batch: OutgoingMessageBatch) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["messages", aci], auth: .device, body: batch)
    }

    /// `GET /messages`: pending envelopes, oldest first.
    public func fetchMessages() async throws(MsgrAPIError) -> IncomingEnvelopeList {
        try await send(.get, ["messages"], auth: .device)
    }

    /// `DELETE /messages/{guid}`: acknowledges one envelope so the server drops it.
    public func acknowledgeMessage(guid: String) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["messages", guid], auth: .device)
    }

    // MARK: - Accounts (device auth)

    /// `PUT /accounts/push`.
    public func setPushToken(_ request: PushTokenRequest) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["accounts", "push"], auth: .device, body: request)
    }

    /// `DELETE /accounts/push`.
    public func clearPushToken() async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["accounts", "push"], auth: .device)
    }

    /// `PUT /accounts/registration-lock` `{pin}` (MSGR-1.4-SERVER): sets or replaces the registration-lock PIN. The PIN
    /// is only ever the request body; it is never stored or logged here.
    public func setRegistrationLock(pin: RegistrationLockPin) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(
            .put,
            ["accounts", "registration-lock"],
            auth: .device,
            body: RegistrationLockRequest(pin: pin.value)
        )
    }

    /// `DELETE /accounts/registration-lock`: clears the registration lock.
    public func clearRegistrationLock() async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["accounts", "registration-lock"], auth: .device)
    }

    /// `PUT /accounts/username/reserve`.
    public func reserveUsername(nickname: String) async throws(MsgrAPIError) -> UsernameReserveResponse {
        try await send(
            .put,
            ["accounts", "username", "reserve"],
            auth: .device,
            body: UsernameReserveRequest(nickname: nickname)
        )
    }

    /// `PUT /accounts/username/confirm`.
    public func confirmUsername(reservationToken: String) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(
            .put,
            ["accounts", "username", "confirm"],
            auth: .device,
            body: UsernameConfirmRequest(reservationToken: reservationToken)
        )
    }

    /// `DELETE /accounts/username`.
    public func deleteUsername() async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["accounts", "username"], auth: .device)
    }

    /// `GET /accounts/username/{usernameHash}`: the aci the username points at, or nil on 404.
    public func lookupUsername(hash: String) async throws(MsgrAPIError) -> String? {
        do throws(MsgrAPIError) {
            let found: UsernameLookupResponse = try await send(.get, ["accounts", "username", hash], auth: .device)
            return found.aci
        } catch .http(status: 404, body: _) {
            return nil
        }
    }

    // MARK: - Blocks (device auth, MSGR-5.7-IOS)

    /// `PUT /accounts/blocks/{aci}` (no body, 204): blocks `aci` for this account. Idempotent. The aci is one
    /// percent-encoded path segment and, like every URL here, is never logged.
    public func block(aci: String) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["accounts", "blocks", aci], auth: .device)
    }

    /// `DELETE /accounts/blocks/{aci}` (204): unblocks `aci`. Idempotent.
    public func unblock(aci: String) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.delete, ["accounts", "blocks", aci], auth: .device)
    }

    /// `GET /accounts/blocks`: every aci this account blocked (`{blocks: [aci, ...]}`), for the launch reconcile.
    public func blockedAcis() async throws(MsgrAPIError) -> [String] {
        let list: BlockList = try await send(.get, ["accounts", "blocks"], auth: .device)
        return list.blocks
    }

    // MARK: - Live delivery (device auth)

    /// The upgrade request for the live-delivery websocket (`GET /v1/websocket`, MSGR-4.7-IOS): the device-auth
    /// `Authorization: Basic` header, on the `wss` scheme (`ws` only for an `http` base URL, which only loopback tests
    /// use). Throws `.missingCredential` without a credential, like every device-auth route.
    public func webSocketRequest() throws(MsgrAPIError) -> URLRequest {
        try Self.socketScheme(makeRequest(.get, ["websocket"], auth: .device))
    }

    // MARK: - Transport

    enum Method: String {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case delete = "DELETE"
        case patch = "PATCH"
    }

    enum RouteAuth {
        case none
        case device
    }

    /// Builds the request for one route. Each path segment is percent-encoded on its own, so an id can never
    /// inject a `/` and reach a different route.
    func makeRequest(
        _ method: Method,
        _ path: [String],
        auth: RouteAuth,
        body: Data? = nil
    ) throws(MsgrAPIError) -> URLRequest {
        var url = baseURL.appending(component: "v1")
        for segment in path {
            url = url.appending(component: segment)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth == .device {
            guard let credential else { throw .missingCredential }
            request.setValue(credential.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        return request
    }

    /// A device-auth route with a JSON body (for routes declared in extensions, e.g. the attachment routes).
    func sendJSON<Response: Decodable>(
        _ method: Method,
        _ path: [String],
        body: some Encodable
    ) async throws(MsgrAPIError) -> Response {
        try await send(method, path, auth: .device, body: body)
    }

    /// A device-auth `GET` (for routes declared in extensions, e.g. the attachment routes).
    func getJSON<Response: Decodable>(_ path: [String]) async throws(MsgrAPIError) -> Response {
        try await send(.get, path, auth: .device)
    }

    func send<Response: Decodable>(
        _ method: Method,
        _ path: [String],
        auth: RouteAuth,
        body: some Encodable
    ) async throws(MsgrAPIError) -> Response {
        let data: Data
        do {
            data = try MsgrWire.makeEncoder().encode(body)
        } catch {
            // Every request type is a plain struct of strings, ints and Data; encoding cannot fail in practice.
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        return try await perform(makeRequest(method, path, auth: auth, body: data))
    }

    func send<Response: Decodable>(
        _ method: Method,
        _ path: [String],
        auth: RouteAuth
    ) async throws(MsgrAPIError) -> Response {
        try await perform(makeRequest(method, path, auth: auth))
    }

    func perform<Response: Decodable>(_ request: URLRequest) async throws(MsgrAPIError) -> Response {
        let (data, http) = try await performRaw(request)
        if Response.self == EmptyBody.self, let empty = EmptyBody() as? Response {
            return empty
        }
        do {
            return try MsgrWire.makeDecoder().decode(Response.self, from: data)
        } catch {
            throw .undecodableResponse(status: http.statusCode)
        }
    }

    /// Sends `request` as it is and returns the 2xx body; a non-2xx is mapped like every route. Used directly only for
    /// the object store's absolute presigned URLs (MSGR-2.9-IOS avatars), which carry no `Authorization` header.
    func performRaw(_ request: URLRequest) async throws(MsgrAPIError) -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw .transport(error)
        } catch {
            throw .transport(URLError(.unknown))
        }
        guard let http = response as? HTTPURLResponse else {
            throw .transport(URLError(.badServerResponse))
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            if http.statusCode == 401, request.value(forHTTPHeaderField: "Authorization") != nil {
                credentialRejection?.fire()
            }
            throw Self.error(
                status: http.statusCode,
                body: data,
                retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
            )
        }
        return (data, http)
    }

    /// The response head and a body stream for `request`, so a caller can stop reading (MsgrClient+BoundedDownload).
    func streamRaw(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try await session.bytes(for: request)
    }

    /// Maps a non-2xx response to its `MsgrAPIError` case. A payload-bearing status whose body does not match
    /// the contract falls back to `.http` instead of inventing a payload.
    static func error(status: Int, body: Data, retryAfterHeader: String?) -> MsgrAPIError {
        let decoder = MsgrWire.makeDecoder()
        switch status {
        case 401:
            return .unauthorized
        case 423:
            guard let locked = try? decoder.decode(LockedBody.self, from: body) else { break }
            return .locked(timeRemaining: locked.timeRemaining)
        case 409:
            guard let mismatched = try? decoder.decode(MismatchedDevices.self, from: body) else { break }
            return .mismatchedDevices(mismatched)
        case 410:
            guard let stale = try? decoder.decode(StaleDevices.self, from: body) else { break }
            return .staleDevices(stale)
        case 429:
            let fromBody = (try? decoder.decode(RateLimitedBody.self, from: body))?.retryAfter
            let fromHeader = retryAfterHeader.flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            return .rateLimited(retryAfter: fromBody ?? fromHeader)
        default:
            break
        }
        return .http(status: status, body: body)
    }
}
