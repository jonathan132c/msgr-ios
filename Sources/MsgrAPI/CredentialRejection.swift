import Foundation

/// MSGR-32.8-IOS: how a client tells its owner that the server refused the DEVICE credential it carried.
///
/// The server answers every device-auth failure with one fixed 401 body, so a 401 alone is not proof that the device
/// was unlinked: the signal only says "a request that carried device auth was answered 401", and the owner decides
/// what that means (the shell re-derives it with one probe before it erases anything).
///
/// Invariants:
/// - It fires exactly when a response is 401 AND the request carried an `Authorization` header — never for a route that
///   sends none (registration, backups, the object store's presigned URLs), a 403, any other status or a transport
///   error.
/// - It carries no status, URL, header, body or credential: the callback gets nothing to log.
public struct CredentialRejectionSignal: Sendable {
    private let handler: @Sendable () -> Void

    public init(_ handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    func fire() {
        handler()
    }
}
