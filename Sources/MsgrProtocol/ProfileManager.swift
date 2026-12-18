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
/// - An actor, so two saves never interleave their uploads. Nothing here logs.
public actor ProfileManager {
    let profiles: ProfileStore
    let client: MsgrClient
    let flags: ProfileFlagRole
    private let clock: PreKeyClock
    let nonce: ProfileCipher.NonceSource
    /// The flag last accepted by the relay in this process (nil at start, so every launch sends once; MSGR-33.7-IOS).
    var lastPublishedFlag: Bool?
    /// True while a `PUT /v1/profile` (an owed save or a flag publish) runs. The actor is reentrant at that await, so
    /// a later write waits in `writeWaiters` and re-reads the setting and the memo only once the earlier one landed —
    /// never a stale memo (MSGR-33.7-IOS review).
    private var writing = false
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []
    /// Runs each time a write starts waiting for an earlier one: the signal a test waits on instead of sleeping.
    private var writeQueuedHook: (@Sendable () -> Void)?

    /// `client` carries this device's credential (`/profile` is device-auth). `flags` says whether this device is the
    /// primary that publishes the screenshot flag or a linked one that never does; it has no default so every caller
    /// states it (MSGR-33.7-IOS).
    public init(
        profiles: ProfileStore,
        client: MsgrClient,
        flags: ProfileFlagRole,
        clock: PreKeyClock = .system,
        nonce: @escaping ProfileCipher.NonceSource = ProfileCipher.randomNonce
    ) {
        self.profiles = profiles
        self.client = client
        self.flags = flags
        self.clock = clock
        self.nonce = nonce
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

    /// Uploads the stored profile when a save is owed; true when this call uploaded it.
    @discardableResult
    public func uploadIfNeeded() async throws(ProfileFailure) -> Bool {
        await beginWrite()
        defer { endWrite() }
        return try await uploadOwed()
    }

    /// Waits until no other profile write runs, then holds the turn until `endWrite` (FIFO hand-off).
    func beginWrite() async {
        guard writing else {
            writing = true
            return
        }
        await withCheckedContinuation { continuation in
            writeWaiters.append(continuation)
            writeQueuedHook?()
        }
    }

    /// Installs `hook`, run whenever a write queues behind one in flight (tests only).
    func whenWriteQueued(_ hook: @escaping @Sendable () -> Void) {
        writeQueuedHook = hook
    }

    /// Hands the turn to the next waiting write, or frees it.
    func endWrite() {
        if writeWaiters.isEmpty {
            writing = false
        } else {
            writeWaiters.removeFirst().resume()
        }
    }

    /// `uploadIfNeeded`'s body; the caller holds the write turn.
    func uploadOwed() async throws(ProfileFailure) -> Bool {
        let stored: LocalProfile?
        do {
            stored = try profiles.localProfile()
        } catch {
            throw .storage
        }
        guard let stored, stored.needsUpload, let savedAt = stored.updatedAt else { return false }
        let key = stored.profileKey
        let nonce = nonce
        let name = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.name ?? "", field: .name, profileKey: key, nonce: nonce)
        }
        let about = try seal { () throws(ProfileCipherError) in
            try ProfileCipher.sealText(stored.about ?? "", field: .about, profileKey: key, nonce: nonce)
        }
        let avatarKey = try await uploadAvatar(of: stored)
        let flag = sealedCurrentFlag(profileKey: key)
        do {
            try await client.putProfile(ProfileWriteRequest(
                nameCiphertext: name,
                aboutCiphertext: about,
                avatarKey: avatarKey,
                flagsCiphertext: flag?.ciphertext
            ))
        } catch {
            throw .request(error)
        }
        if let flag {
            lastPublishedFlag = flag.allowed
        }
        do {
            return try profiles.markUploaded(savedAt: savedAt, avatarKey: avatarKey)
        } catch {
            throw .storage
        }
    }

    /// The object key of the stored avatar, uploading it first when it has none yet; nil without an avatar.
    func uploadAvatar(of stored: LocalProfile) async throws(ProfileFailure) -> String? {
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

    func seal<T>(_ body: () throws(ProfileCipherError) -> T) throws(ProfileFailure) -> T {
        do {
            return try body()
        } catch .plaintextTooLong {
            throw .tooLarge
        } catch {
            throw .cipher
        }
    }
}
