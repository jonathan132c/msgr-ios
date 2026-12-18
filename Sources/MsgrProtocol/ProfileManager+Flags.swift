import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Whether this device may publish the account's screenshot flag (MSGR-33.7-IOS).
///
/// A REQUIRED `ProfileManager.init` parameter with no default, so every construction states which device it is. The
/// shell derives it from the stored credential's device id (1 is the primary), never from the idiom or a layout.
public enum ProfileFlagRole: Sendable {
    /// The primary device (deviceId 1): publishes `screenshotsAllowed` read from its own Block screenshots setting.
    /// `screenshotsAllowed` throws when the setting cannot be read; the flag is then left out of the write and the
    /// relay keeps the value it stores.
    case primary(screenshotsAllowed: @Sendable () throws -> Bool)
    /// A linked device (an iPad, always): never writes the flag.
    case linked
}

extension ProfileManager {
    /// The sealed flag for this write, or nil when this is a linked device, the setting cannot be read, or the seal
    /// fails: in each case the field is OMITTED, so the relay keeps its stored value.
    func sealedCurrentFlag(profileKey: Data) -> (ciphertext: String, allowed: Bool)? {
        guard case let .primary(read) = flags, let allowed = try? read(), let sealed = try? ProfileCipher.sealFlags(
            screenshotsAllowed: allowed,
            profileKey: profileKey,
            nonce: nonce
        ) else { return nil }
        return (sealed, allowed)
    }

    /// Publishes the primary device's flag when it differs from the last one sent in this process (so every launch
    /// sends once, and a change of the setting sends again); true when this call sent it.
    ///
    /// - A linked device returns false and sends nothing.
    /// - Nothing is sent before a profile was ever saved (`updatedAt == nil`), so no empty-name profile is created: the
    ///   flag then travels with the first profile save.
    /// - A write owed for other reasons goes through `uploadIfNeeded`, which carries the flag too.
    /// - `PUT /v1/profile` requires the name and about, so the stored ones are re-sealed and the stored avatar key is
    ///   re-sent.
    /// - The memo is set only after a 2xx, so a failed write is retried by the next call.
    /// - Profile writes are serialised (`beginWrite`): a call made while a PUT is in flight waits for it, then compares
    ///   the setting it reads THEN with the memo that PUT left, so a toggle undone mid-PUT is still sent and two calls
    ///   for one value send one PUT.
    @discardableResult
    public func publishFlagsIfNeeded() async throws(ProfileFailure) -> Bool {
        guard case .primary = flags else { return false }
        await beginWrite()
        defer { endWrite() }
        return try await publishOwedFlag()
    }

    /// `publishFlagsIfNeeded`'s body; the caller holds the write turn.
    private func publishOwedFlag() async throws(ProfileFailure) -> Bool {
        let stored: LocalProfile?
        do {
            stored = try profiles.localProfile()
        } catch {
            throw .storage
        }
        guard let stored, stored.updatedAt != nil else { return false }
        if stored.needsUpload {
            return try await uploadOwed()
        }
        guard let flag = sealedCurrentFlag(profileKey: stored.profileKey), flag.allowed != lastPublishedFlag else {
            return false
        }
        let key = stored.profileKey
        let nonce = nonce
        let name = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.name ?? "", field: .name, profileKey: key, nonce: nonce)
        }
        let about = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.about ?? "", field: .about, profileKey: key, nonce: nonce)
        }
        let avatarKey = try await uploadAvatar(of: stored)
        do {
            try await client.putProfile(ProfileWriteRequest(
                nameCiphertext: name,
                aboutCiphertext: about,
                avatarKey: avatarKey,
                flagsCiphertext: flag.ciphertext
            ))
        } catch {
            throw .request(error)
        }
        lastPublishedFlag = flag.allowed
        return true
    }
}
