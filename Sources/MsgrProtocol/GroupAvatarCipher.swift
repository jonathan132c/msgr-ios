import Foundation
import LibSignalClient

/// The group photo's file cipher (MSGR-6.16-IOS), adopting msgr-desktop's scheme (`groups-codec.ts` groupAvatarKey /
/// sealGroupAvatar / openGroupAvatar) as the cross-client contract of docs/content-schema.md "Group state".
///
/// The published group state names its photo only by `avatarAttachmentId`; no document carries a file key. So the key
/// is derived from what every member holds: HKDF-SHA256 (LibSignalClient's `hkdf`, as `ProfileCipher`) over the
/// 32-byte group key, empty salt, info `msgr-group-avatar-v1` || 0x00 || the attachment id (lowercase UUID, UTF-8),
/// 32 bytes. The uploaded blob is a fresh random 12-byte base nonce followed by the chunked AEAD of `AttachmentCipher`
/// under that key — so a relay repeating an attachment id never gets two photos under one key and nonce. The AEAD tags
/// are the blob's integrity check: the state carries no digest.
///
/// Relay-held metadata crypto like `GroupStateCipher`, never message crypto; nothing here logs, errors are
/// payload-free.
public enum GroupAvatarCipher {
    /// The HKDF info prefix (msgr-desktop `groupAvatarInfo`).
    public static let info = "msgr-group-avatar-v1"

    /// The largest group photo a reader accepts: 32 MiB, msgr-desktop's own picker limit for the JPEG it seals
    /// (`maxImageBytes`), so every photo a desktop can set still opens while a larger blob is refused.
    public static let maxJPEGLength = 32 * 1_048_576

    /// The largest blob a reader downloads or opens: the nonce plus the chunked AEAD of a `maxJPEGLength` photo.
    public static let maxBlobLength = AttachmentCipher.nonceSize + maxJPEGLength
        + AttachmentCipher.tagSize * ((maxJPEGLength + AttachmentCipher.chunkSize - 1) / AttachmentCipher.chunkSize)

    /// The file key of the photo stored under `attachmentId` for a group keyed `groupKey`. Throws `.invalidKey` for a
    /// key that is not 32 bytes or an id that is not a lowercase UUID (desktop refuses both).
    public static func avatarKey(groupKey: Data, attachmentId: String) throws(AttachmentCipherError) -> Data {
        guard groupKey.count == GroupStateCipher.keyLength, isLowercaseUUID(attachmentId) else { throw .invalidKey }
        var label = Data(Self.info.utf8)
        label.append(0)
        label.append(Data(attachmentId.utf8))
        do {
            return try hkdf(outputLength: 32, inputKeyMaterial: groupKey, salt: Data(), info: label)
        } catch {
            throw .invalidKey
        }
    }

    /// `jpeg` sealed as the blob a member uploads: `nonce` (12 bytes, fresh per upload) || chunked AEAD.
    public static func sealAvatar(
        _ jpeg: Data,
        groupKey: Data,
        attachmentId: String,
        nonce: Data = AttachmentCipher.generateNonce()
    ) throws(AttachmentCipherError) -> Data {
        let key = try avatarKey(groupKey: groupKey, attachmentId: attachmentId)
        return try nonce + AttachmentCipher.seal(jpeg, key: key, nonce: nonce)
    }

    /// The JPEG `blob` holds; `.authenticationFailed` when it is shorter than a nonce, longer than `maxBlobLength`
    /// (refused before anything is copied or decrypted), altered, or sealed under another key or id.
    public static func openAvatar(
        _ blob: Data,
        groupKey: Data,
        attachmentId: String
    ) throws(AttachmentCipherError) -> Data {
        guard blob.count >= AttachmentCipher.nonceSize, blob.count <= maxBlobLength else {
            throw .authenticationFailed
        }
        let key = try avatarKey(groupKey: groupKey, attachmentId: attachmentId)
        let split = blob.index(blob.startIndex, offsetBy: AttachmentCipher.nonceSize)
        return try AttachmentCipher.open(Data(blob[split...]), key: key, nonce: Data(blob[..<split]))
    }

    /// Whether `id` is a UUID written in lowercase (the only form desktop seals or opens).
    static func isLowercaseUUID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && id == id.lowercased()
    }
}
