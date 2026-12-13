import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Why saving or uploading the own profile failed. Payload-free except `request`, which carries only a status and a
/// server body (never the profile).
public enum ProfileFailure: Error, Equatable, Sendable {
    /// The profile could not be read or written locally (or has no key yet).
    case storage
    /// A field does not fit (`ProfileCipher`'s buckets, the 1 MiB avatar cap). Nothing was saved.
    case tooLarge
    /// LibSignalClient could not seal the profile.
    case cipher
    /// The server or the object store refused, or could not be reached; the save stays owed and is retried.
    case request(MsgrAPIError)
}

/// The own profile's lifecycle (MSGR-2.9-IOS): save an edit locally, seal it under the account's profile key and
/// upload it.
///
/// Invariants:
/// - `save` validates and seals before it stores anything, stores the edit with `needs_upload` = 1, then uploads; the
///   flag is cleared only after `PUT /profile` answered 2xx (`ProfileStore.markUploaded` for that same save), so a
///   failure (offline, 5xx) leaves it owed and `uploadIfNeeded` — run on every launch and foreground — retries it.
/// - Only ciphertext leaves: the name and about text as `ProfileCipher` base64, the avatar as `ProfileCipher` sealed
///   bytes PUT to the object store's presigned URL with exactly the headers `upload-url` returned and no
///   `Authorization`. The profile key itself is never sent to the server. A profile never carries a phone number.
/// - An avatar already uploaded for the stored picture is not uploaded again (its object key is re-sent, which the
///   server accepts without a new claim).
/// - The screenshot flag (MSGR-33.7-IOS, `docs/profile-cipher.md` "Flags") is published by the PRIMARY device only:
///   `isPrimary` is `client.credential?.deviceId == 1` — the credential that authorizes the PUT, never the UI idiom —
///   so a linked device (an iPad, always deviceId >= 2) puts NO `flagsCiphertext` key in any body, and the relay keeps
///   the phone's value. A primary seals `screenshotsAllowed()` (nil = the setting is unreadable: the key is omitted
///   and the flag stays owed) into every PUT it makes, and PUTs for the flag alone on the first `uploadIfNeeded` after
///   launch and after each `screenshotSettingChanged()` (`flagsOwed`); a flag-only PUT re-seals the stored name and
///   about, re-sends the stored avatar key and never uploads the avatar again or touches `needs_upload`. The flag is
///   owed again until a 2xx answers a PUT that carried it (a change that arrives meanwhile keeps it owed:
///   `flagEpoch`).
/// - An actor, so two saves never interleave their uploads. Nothing here logs.
public actor ProfileManager {
    private let profiles: ProfileStore
    private let client: MsgrClient
    private let clock: PreKeyClock
    private let nonce: ProfileCipher.NonceSource
    private let isPrimary: Bool
    private let screenshotsAllowed: @Sendable () -> Bool?
    private var flagsOwed = true
    private var flagEpoch = 0

    /// `client` carries this device's credential (`/profile` is device-auth). `screenshotsAllowed` answers whether
    /// this device allows screenshots right now (`!blockScreenshots`), nil while the setting cannot be read; it has no
    /// default so every caller decides where the flag comes from.
    public init(
        profiles: ProfileStore,
        client: MsgrClient,
        screenshotsAllowed: @escaping @Sendable () -> Bool?,
        clock: PreKeyClock = .system,
        nonce: @escaping ProfileCipher.NonceSource = ProfileCipher.randomNonce
    ) {
        self.profiles = profiles
        self.client = client
        self.clock = clock
        self.nonce = nonce
        self.screenshotsAllowed = screenshotsAllowed
        isPrimary = client.credential?.deviceId == 1
    }

    /// The stored profile, for the editor; nil before the key exists.
    public func current() throws(ProfileFailure) -> LocalProfile? {
        do {
            return try profiles.localProfile()
        } catch {
            throw .storage
        }
    }

    /// Stores the edit and uploads it. When the upload fails the edit is still stored (and owed): the error says so.
    public func save(name: ProfileName?, about: ProfileAbout, avatar: Data?) async throws(ProfileFailure) {
        let key = try storedKey()
        // Refuse what cannot be sealed before anything is stored, so a stored edit is always uploadable.
        _ = try seal { () throws(ProfileCipherError) in
            _ = try ProfileCipher.sealText(name?.value ?? "", field: .name, profileKey: key, nonce: nonce)
            _ = try ProfileCipher.sealText(about.value, field: .about, profileKey: key, nonce: nonce)
            if let avatar, avatar.count + ProfileCipher.overhead > ProfileCipher.maxAvatarCiphertext {
                throw ProfileCipherError.plaintextTooLong
            }
        }
        do {
            try profiles.saveLocalProfile(
                name: name,
                about: about,
                avatar: avatar,
                now: Int64(clamping: clock.nowMilliseconds)
            )
        } catch {
            throw .storage
        }
        _ = try await uploadIfNeeded()
    }

    /// The Block screenshots setting changed (MSGR-33.7-IOS): on the primary device the flag is owed again and is
    /// published now; true when this call uploaded it. A linked device returns false and makes no request. A failed
    /// upload throws and leaves the flag owed, so the next `uploadIfNeeded` (launch, foreground) sends it.
    @discardableResult
    public func screenshotSettingChanged() async throws(ProfileFailure) -> Bool {
        guard isPrimary else { return false }
        flagEpoch += 1
        flagsOwed = true
        return try await uploadIfNeeded()
    }

    /// Uploads the stored profile when a save or (on the primary device) the screenshot flag is owed; true when this
    /// call uploaded it.
    @discardableResult
    public func uploadIfNeeded() async throws(ProfileFailure) -> Bool {
        let stored: LocalProfile?
        do {
            stored = try profiles.localProfile()
        } catch {
            throw .storage
        }
        guard let stored else { return false }
        let epoch = flagEpoch
        let savedAt = stored.needsUpload ? stored.updatedAt : nil
        let allowed = isPrimary ? screenshotsAllowed() : nil
        guard savedAt != nil || (allowed != nil && flagsOwed) else { return false }
        // A flag-only PUT re-sends the stored avatar key; with a picture but no key there is nothing safe to send.
        guard savedAt != nil || stored.avatar == nil || stored.avatarKey != nil else { return false }
        let text = try sealedText(of: stored)
        let flagsCiphertext = try sealedFlag(allowed, key: stored.profileKey)
        let avatarKey = try await avatarKey(for: stored, saving: savedAt != nil)
        do {
            try await client.putProfile(ProfileWriteRequest(
                nameCiphertext: text.name,
                aboutCiphertext: text.about,
                avatarKey: avatarKey,
                flagsCiphertext: flagsCiphertext
            ))
        } catch {
            throw .request(error)
        }
        if flagsCiphertext != nil, flagEpoch == epoch {
            flagsOwed = false
        }
        guard let savedAt else { return true }
        do {
            return try profiles.markUploaded(savedAt: savedAt, avatarKey: avatarKey)
        } catch {
            throw .storage
        }
    }

    /// The stored name and about, sealed.
    private func sealedText(of stored: LocalProfile) throws(ProfileFailure) -> (name: String, about: String) {
        let key = stored.profileKey
        let nonce = nonce
        let name = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.name ?? "", field: .name, profileKey: key, nonce: nonce)
        }
        let about = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.about ?? "", field: .about, profileKey: key, nonce: nonce)
        }
        return (name, about)
    }

    /// The sealed screenshot flag for `allowed`; nil (the body then has no key) while the setting is unreadable or this
    /// device is not the primary.
    private func sealedFlag(_ allowed: Bool?, key: Data) throws(ProfileFailure) -> String? {
        guard let allowed else { return nil }
        let nonce = nonce
        return try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealFlags(screenshotsAllowed: allowed, profileKey: key, nonce: nonce)
        }
    }

    /// The avatar key the PUT names: the stored one for a flag-only PUT (never an upload), else `uploadAvatar`'s.
    private func avatarKey(for stored: LocalProfile, saving: Bool) async throws(ProfileFailure) -> String? {
        if saving {
            return try await uploadAvatar(of: stored)
        }
        return stored.avatarKey
    }

    /// The object key of the stored avatar, uploading it first when it has none yet; nil without an avatar.
    private func uploadAvatar(of stored: LocalProfile) async throws(ProfileFailure) -> String? {
        guard let avatar = stored.avatar else { return nil }
        if let existing = stored.avatarKey {
            return existing
        }
        let key = stored.profileKey
        let nonce = nonce
        let sealed = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealAvatar(avatar, profileKey: key, nonce: nonce)
        }
        do {
            let upload = try await client.avatarUploadURL(contentLength: sealed.count)
            guard let url = URL(string: upload.uploadUrl) else {
                throw MsgrAPIError.transport(URLError(.badURL))
            }
            try await client.uploadAvatar(to: url, headers: upload.uploadHeaders, body: sealed)
            return upload.avatarKey
        } catch let error as MsgrAPIError {
            throw .request(error)
        } catch {
            throw .request(.transport(URLError(.unknown)))
        }
    }

    private func storedKey() throws(ProfileFailure) -> Data {
        do {
            guard let key = try profiles.localProfileKey() else { throw ProfileFailure.storage }
            return key
        } catch {
            throw .storage
        }
    }

    private func seal<T>(_ body: () throws(ProfileCipherError) -> T) throws(ProfileFailure) -> T {
        do {
            return try body()
        } catch .plaintextTooLong {
            throw .tooLarge
        } catch {
            throw .cipher
        }
    }
}
