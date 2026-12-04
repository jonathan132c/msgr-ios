import CryptoKit
import Foundation
import Security

/// The group state the relay holds only as `stateCiphertext` (MSGR-6.3-IOS): the name, description, avatar attachment
/// id
/// and disappearing-message timer. `docs/content-schema.md` ("Group state") is the cross-client contract.
///
/// Its `description` property is the group's description text, so it deliberately does not conform to
/// `CustomStringConvertible`; nothing here is meant for a log or an error.
public struct GroupState: Equatable, Sendable {
    public var name: String
    public var description: String
    public var avatarAttachmentId: String?
    /// Seconds; 0 is Off.
    public var timerSeconds: Int

    public init(name: String, description: String, avatarAttachmentId: String? = nil, timerSeconds: Int = 0) {
        self.name = name
        self.description = description
        self.avatarAttachmentId = avatarAttachmentId
        self.timerSeconds = timerSeconds
    }

    /// The canonical JSON both clients seal: sorted keys, no whitespace, `/` unescaped, `avatarAttachmentId` omitted
    /// when nil (the content-document rules).
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let wire = Wire(
                name: name,
                description: description,
                avatarAttachmentId: avatarAttachmentId,
                timerSeconds: timerSeconds
            )
            return try encoder.encode(wire)
        } catch {
            preconditionFailure("the group state failed to encode")
        }
    }

    /// The state `data` holds, or nil when it is not that JSON shape.
    public static func decode(_ data: Data) -> GroupState? {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), wire.timerSeconds >= 0 else { return nil }
        return GroupState(
            name: wire.name,
            description: wire.description,
            avatarAttachmentId: wire.avatarAttachmentId,
            timerSeconds: wire.timerSeconds
        )
    }

    private struct Wire: Codable {
        let name: String
        let description: String
        let avatarAttachmentId: String?
        let timerSeconds: Int
    }
}

/// Seals and opens `stateCiphertext` under the 32-byte group key: AES-256-GCM (CryptoKit) over `GroupState.encoded()`,
/// written as CryptoKit's combined form, nonce (12 random bytes) || ciphertext || tag (16 bytes).
///
/// This is relay-held METADATA crypto, like `UsernameManager`'s SHA-256 lookup digest — it never touches message
/// content. Every message, including the group key itself on its way to a member, is still LibSignalClient ciphertext
/// (`MessageSender`); the key reaches this type only from the encrypted store.
public enum GroupStateCipher {
    /// The group key's length in bytes.
    public static let keyLength = 32

    /// `state` sealed under `key` with a fresh random nonce. Throws `.invalidState` for a key that is not 32 bytes.
    public static func seal(_ state: GroupState, key: Data) throws(GroupFailure) -> Data {
        guard key.count == keyLength else { throw .invalidState }
        do {
            let box = try AES.GCM.seal(state.encoded(), using: SymmetricKey(data: key))
            guard let combined = box.combined else { throw GroupFailure.invalidState }
            return combined
        } catch {
            throw .invalidState
        }
    }

    /// The state `ciphertext` holds under `key`; `.invalidState` when the key is wrong, the bytes were altered or the
    /// plaintext is not a group state.
    public static func open(_ ciphertext: Data, key: Data) throws(GroupFailure) -> GroupState {
        guard key.count == keyLength else { throw .invalidState }
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: SymmetricKey(data: key))
        } catch {
            throw .invalidState
        }
        guard let state = GroupState.decode(plaintext) else { throw .invalidState }
        return state
    }

    /// 32 bytes from the system CSPRNG (`SecRandomCopyBytes`): a new group key.
    public static func randomKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        guard SecRandomCopyBytes(kSecRandomDefault, keyLength, &bytes) == errSecSuccess else {
            preconditionFailure("the system random number generator failed")
        }
        return Data(bytes)
    }
}

/// Why a group operation failed (MSGR-6.3-IOS). Payload-free on purpose: no case carries a group name, a member, an
/// aci,
/// a key or an underlying error description.
public enum GroupFailure: Error, Equatable, Sendable {
    /// The client carries no device credential.
    case missingCredential
    /// The group (or the invite link) does not exist, or this device does not know it.
    case notFound
    /// The server refused: not a member, not an admin, or a pending joiner.
    case forbidden
    /// `PATCH /groups/{id}` answered 409 again after the one refetch-and-retry.
    case revisionConflict
    /// The group already has the most members it can hold.
    case groupFull
    /// MSGR-31.12-IOS: `POST /groups/join/{linkId}` answered 410 — the invite link was reset or turned off.
    case inviteExpired
    /// The state could not be sealed or opened (no key yet, a wrong key, altered bytes).
    case invalidState
    /// A key or sender-key message could not be delivered to a member.
    case distributionFailed(MessageSendFailure)
    /// The request did not complete (offline, an unexpected status, an undecodable response).
    case network
    /// The encrypted database could not be read or written.
    case storage
}
