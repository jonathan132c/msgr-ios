import Foundation

/// Every way a `MsgrClient` call can fail, typed so callers switch on meaning instead of status codes.
///
/// A status whose body carries a payload (423, 409, 410, 429) is mapped to its named case only when the
/// body decodes as the wire contract says; a body that does not fit falls back to `.http(status:body:)`
/// rather than inventing a payload. (409 and 410 are also used by the username routes with a different
/// meaning and no device lists — those arrive as `.http`.)
public enum MsgrAPIError: Error, Equatable, Sendable {
    /// Any non-2xx status without a more specific case, with the raw response body.
    case http(status: Int, body: Data)
    /// 401: the device credential is missing, wrong, or the device was unlinked.
    case unauthorized
    /// 423 `{timeRemaining}`: the number carries a registration lock; `timeRemaining` is as the server sent it.
    case locked(timeRemaining: Int64)
    /// 409 on `PUT /messages/{aci}`: the batch's device list differs from the account's.
    case mismatchedDevices(MismatchedDevices)
    /// 410 on `PUT /messages/{aci}`: some destination devices have re-registered.
    case staleDevices(StaleDevices)
    /// 429: rate limited; `retryAfter` (seconds) comes from the body's `retryAfter`, else the `Retry-After`
    /// header, else nil when the server named no delay.
    case rateLimited(retryAfter: Int64?)
    /// The request never produced an HTTP response (offline, TLS failure, timeout, ATS refusal).
    case transport(URLError)
    /// A device-auth route was called on a client built without a `DeviceCredential`; nothing was sent.
    case missingCredential
    /// A 2xx response whose body did not decode as the route's response type.
    case undecodableResponse(status: Int)
    /// An attachment id (from a peer's message or the server) that is not a UUID; nothing was sent for it
    /// (MSGR-5.5-IOS).
    case invalidAttachmentID
    /// The server returned an attachment upload / download URL that is not an absolute https URL; it was not used
    /// (MSGR-5.5-IOS).
    case insecureObjectURL
}

public extension MsgrAPIError {
    /// The server's machine-readable error code (`ServerErrorEnvelope.error.code`) when this is `.http` and its body is
    /// the error envelope; nil otherwise. The only way to tell apart statuses the server reuses, such as 409
    /// `IDENTITY_KEY_MISMATCH` and 409 `PREKEY_POOL_FULL` on `PUT /keys`.
    var serverErrorCode: String? {
        guard case let .http(_, body) = self else { return nil }
        return (try? MsgrWire.makeDecoder().decode(ServerErrorEnvelope.self, from: body))?.error.code
    }
}
