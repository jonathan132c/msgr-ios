import Foundation

/// Why the new device's provisioning socket ended without an envelope (MSGR-32.2-IOS). Payload-free: no case carries
/// the address or a frame.
public enum ProvisioningSocketFailure: Error, Equatable, Sendable {
    /// The server closed the socket with 4408 (`CLOSE_PROVISIONING_TIMEOUT`): the address waited 10 minutes unused.
    case expired
    /// The socket ended with any other close code.
    case closed
    /// The upgrade failed or the connection dropped without a close frame.
    case network
    /// A frame did not match the contract (the address frame or the envelope frame); the socket is cancelled.
    case malformed
}

/// The new device's provisioning socket (MSGR-32.2-IOS, `WS /v1/provisioning/address` of MSGR-7.1-SERVER,
/// docs/provisioning.md): ONE unauthenticated connection whose first frame is `{"address": "<22 base64url chars>"}`
/// and whose second, if the phone links, is the `PUT /provisioning/{address}` body exactly as the phone sent it, after
/// which the server closes it.
///
/// Invariants:
/// - `open` returns only once the address frame decoded strictly: a JSON object with exactly the key `address`, whose
///   value is 22 characters of unpadded base64url (16 random bytes). Anything else cancels the socket (`.malformed`).
/// - `envelope()` decodes the second frame strictly: at most `ProvisioningEnvelopeBody.maxEncodedSize` bytes, a JSON
///   object with exactly `ephemeralPublicKey`, `nonce` and `ciphertext`, each canonical padded standard base64, a
///   12-byte nonce and a ciphertext longer than its 16-byte tag. The ephemeral key's own shape (33 bytes, type byte
///   0x05) is the opener's check (MsgrProtocol), so a refusal there is a protocol refusal, not a transport one.
/// - A close with code 4408 is `.expired`; any other close code `.closed`; an end without a close frame `.network`.
/// - `cancel()` is the explicit stop (close code 1000); nothing here logs (SwiftLint no_logging_in_api).
public final class ProvisioningSocket: Sendable {
    /// The server's close code for an address that waited its 10 minutes (`CLOSE_PROVISIONING_TIMEOUT`).
    public static let expiredCloseCode = 4408
    /// The explicit stop's close code.
    public static let stopCloseCode = 1000
    /// Characters in a provisioning address (unpadded base64url of 16 bytes, `PROVISIONING_ADDRESS_LENGTH`).
    public static let addressLength = 22

    /// The address the server assigned this socket: where the phone's `PUT /provisioning/{address}` lands.
    public let address: String
    private let connection: any WebSocketConnection

    private init(address: String, connection: any WebSocketConnection) {
        self.address = address
        self.connection = connection
    }

    /// Opens the socket for `client`'s server and reads its address frame.
    public static func open(
        client: MsgrClient,
        connector: any WebSocketConnecting
    ) async throws(ProvisioningSocketFailure) -> ProvisioningSocket {
        let connection: any WebSocketConnection
        do {
            connection = try await connector.connect(client.provisioningSocketRequest())
        } catch {
            throw .network
        }
        let frame = await connection.receive()
        guard let text = text(of: frame) else {
            throw failure(for: frame, cancelling: connection)
        }
        guard let address = decodeAddress(text) else {
            connection.cancel(code: stopCloseCode)
            throw .malformed
        }
        return ProvisioningSocket(address: address, connection: connection)
    }

    /// The phone's envelope: waits for the second frame.
    public func envelope() async throws(ProvisioningSocketFailure) -> ProvisioningEnvelopeBody {
        let frame = await connection.receive()
        guard let text = Self.text(of: frame) else {
            throw Self.failure(for: frame, cancelling: connection)
        }
        guard let body = Self.decodeEnvelope(text) else {
            connection.cancel(code: Self.stopCloseCode)
            throw .malformed
        }
        return body
    }

    /// The explicit stop: closes the socket with 1000 and releases it.
    public func cancel() {
        connection.cancel(code: Self.stopCloseCode)
    }

    // MARK: - Strict frame decoding

    /// The address frame's address, or nil unless it is exactly `{"address": <22 base64url characters>}`.
    static func decodeAddress(_ text: String) -> String? {
        guard text.utf8.count <= 256, let object = jsonObject(text), Set(object.keys) == ["address"],
              let address = object["address"] as? String, address.count == addressLength, isBase64URL(address)
        else { return nil }
        return address
    }

    /// The envelope frame's body, or nil unless it is exactly the contract's three canonical base64 fields.
    static func decodeEnvelope(_ text: String) -> ProvisioningEnvelopeBody? {
        guard text.utf8.count <= ProvisioningEnvelopeBody.maxEncodedSize, let object = jsonObject(text),
              Set(object.keys) == ["ephemeralPublicKey", "nonce", "ciphertext"],
              let ephemeral = canonicalBase64(object["ephemeralPublicKey"]),
              let nonce = canonicalBase64(object["nonce"]), nonce.count == 12,
              let ciphertext = canonicalBase64(object["ciphertext"]), ciphertext.count > 16
        else { return nil }
        return ProvisioningEnvelopeBody(ephemeralPublicKey: ephemeral, nonce: nonce, ciphertext: ciphertext)
    }

    /// The bytes of a canonical padded standard base64 string (re-encoding gives the same text), else nil.
    static func canonicalBase64(_ value: Any?) -> Data? {
        guard let text = value as? String, !text.isEmpty, let data = Data(base64Encoded: text),
              data.base64EncodedString() == text
        else { return nil }
        return data
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func isBase64URL(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A" ... "Z", "a" ... "z", "0" ... "9", "-", "_": true
            default: false
            }
        }
    }

    private static func text(of frame: WebSocketFrame) -> String? {
        switch frame {
        case let .text(text): text
        case let .data(data): String(data: data, encoding: .utf8)
        case .closed: nil
        }
    }

    /// The failure a non-text frame stands for; anything but a close is a malformed frame. The connection is cancelled
    /// in EVERY case — after a close too (harmless on an ended task) — because cancelling is what invalidates the
    /// per-attempt URLSession and releases its delegate; `open` builds no socket on this path, so nobody else would.
    private static func failure(
        for frame: WebSocketFrame,
        cancelling connection: any WebSocketConnection
    ) -> ProvisioningSocketFailure {
        connection.cancel(code: stopCloseCode)
        switch frame {
        case .closed(code: .some(expiredCloseCode)):
            return .expired
        case .closed(code: nil):
            return .network
        case .closed:
            return .closed
        case .text, .data:
            return .malformed
        }
    }
}
