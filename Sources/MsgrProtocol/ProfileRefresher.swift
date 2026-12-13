import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// What one peer-profile fetch did.
public enum ProfileRefreshOutcome: Equatable, Sendable {
    /// The profile decrypted and was stored; the conversation title follows.
    case updated
    /// The account has no profile (404); the username fallback stays the name.
    case noProfile
    /// The answer did not open under the shared key; the previous name is kept and the fetch is not retried hot.
    case undecryptable
    /// A transient failure (offline, 5xx, 429, 408, 401); the fetch stays owed, retried after a backoff.
    case failed
    /// Nothing to do: no key is known for the peer (nothing could decrypt a profile), or it is backing off or fresh.
    case skipped
}

/// Fetches, decrypts and caches peer profiles (MSGR-2.9-IOS).
///
/// Invariants:
/// - A fetch happens only for a peer whose profile key this device holds (learned from an encrypted message); a
///   keyless peer is never fetched, so nothing is downloaded that could not be decrypted.
/// - Each fetch is `GET /profile/{aci}`, then `ProfileCipher` under the stored key, then `PeerProfileStore.recordFetch`
///   against that same key — which retitles the direct conversation in its own transaction, so every surface reading
///   `conversations.title` updates live.
/// - A transient failure records a backoff (`UploadBackoff`'s 1 s, 2 s, 4 s … 60 s schedule, per peer) and keeps the
///   fetch owed, so a later `refreshPending` (after a drain, on foreground) retries it without the peer sharing the key
///   again. A 404 or an undecryptable answer completes the fetch without touching the stored name. A failed avatar
///   download or decryption keeps the previous avatar.
/// - The avatar is downloaded again only when the response's opaque `updatedAt` token differs from the one stored with
///   the current avatar (MSGR-2.15-IOS): an unchanged profile costs no object-store GET, a changed one always replaces
///   the stored JPEG on this fetch, never cached forever.
/// - The peer's screenshot flag (MSGR-33.7-IOS) is opened from the same response with the same key and stored with the
///   fetch: `true` only when `flagsCiphertext` opens to exactly `screenshotsAllowed: true`; absent, tampered or
///   non-canonical is stored as false and never fails the fetch. A transient failure (the `failed` outcome) keeps the
///   previously stored flag; a 404 or an undecryptable name clears it.
/// - `refreshPending` calls never overlap: a call made while one runs waits for it and then runs once more, so a key
///   learned meanwhile is not missed and no peer is fetched twice at once.
/// - An actor; nothing here logs.
public actor ProfileRefresher {
    private let peers: PeerProfileStore
    private let client: MsgrClient
    private let clock: PreKeyClock
    private var pendingRun: Task<Int, Never>?
    private var rerun = false

    /// `client` carries this device's credential (`/profile/{aci}` is device-auth).
    public init(peers: PeerProfileStore, client: MsgrClient, clock: PreKeyClock = .system) {
        self.peers = peers
        self.client = client
        self.clock = clock
    }

    /// Fetches every owed profile whose backoff has passed; how many were updated.
    @discardableResult
    public func refreshPending() async -> Int {
        if let pendingRun {
            rerun = true
            return await pendingRun.value
        }
        let run = Task { await self.runPending() }
        pendingRun = run
        let updated = await run.value
        pendingRun = nil
        return updated
    }

    /// Re-fetches every keyed profile last fetched before `age` ago (so a peer's edit arrives); how many were updated.
    @discardableResult
    public func refreshStale(olderThan age: Duration) async -> Int {
        let now = nowMilliseconds
        guard let stale = try? peers.staleProfiles(olderThan: now - Self.milliseconds(age), now: now) else { return 0 }
        var updated = 0
        for fetch in stale where await self.fetch(fetch) == .updated {
            updated += 1
        }
        return updated
    }

    /// Fetches `aci`'s profile now when its key is known and it is owed or older than `age`; `.skipped` otherwise.
    @discardableResult
    public func refresh(aci: String, ifOlderThan age: Duration = .zero) async -> ProfileRefreshOutcome {
        guard let profile = try? peers.profile(aci: aci), let key = profile.profileKey else { return .skipped }
        let now = nowMilliseconds
        if let next = profile.nextFetchAt, next > now {
            return .skipped
        }
        if !profile.needsFetch, let fetchedAt = profile.fetchedAt, fetchedAt >= now - Self.milliseconds(age) {
            return .skipped
        }
        return await fetch(PeerProfileFetch(aci: profile.aci, profileKey: key))
    }

    /// `refresh(aci:ifOlderThan:)` for the peer of a direct conversation (opening it); `.skipped` for any other.
    @discardableResult
    public func refresh(conversationID: String, ifOlderThan age: Duration) async -> ProfileRefreshOutcome {
        guard let aci = try? peers.peerAci(conversationID: conversationID) else { return .skipped }
        return await refresh(aci: aci, ifOlderThan: age)
    }

    // MARK: - Private

    private func runPending() async -> Int {
        var updated = 0
        repeat {
            rerun = false
            let pending = (try? peers.pendingFetches(now: nowMilliseconds)) ?? []
            for fetch in pending where await self.fetch(fetch) == .updated {
                updated += 1
            }
        } while rerun
        return updated
    }

    private func fetch(_ fetch: PeerProfileFetch) async -> ProfileRefreshOutcome {
        let response: ProfileResponse?
        do {
            response = try await client.fetchProfile(aci: fetch.aci)
        } catch where Self.isTransient(error) {
            recordFailure(fetch.aci)
            return .failed
        } catch {
            _ = try? peers.recordFetchWithoutProfile(aci: fetch.aci, key: fetch.profileKey, now: nowMilliseconds)
            return .noProfile
        }
        guard let response else {
            _ = try? peers.recordFetchWithoutProfile(aci: fetch.aci, key: fetch.profileKey, now: nowMilliseconds)
            return .noProfile
        }
        let key = fetch.profileKey
        guard let rawName = try? ProfileCipher.openText(response.nameCiphertext, field: .name, profileKey: key) else {
            _ = try? peers.recordFetchWithoutProfile(aci: fetch.aci, key: key, now: nowMilliseconds)
            return .undecryptable
        }
        let about = (try? ProfileCipher.openText(response.aboutCiphertext, field: .about, profileKey: key))
            .flatMap(ProfileAbout.init)
        let stored = try? peers.profile(aci: fetch.aci)
        let avatar = await avatar(response, key: key, stored: stored)
        // MSGR-33.7-IOS: the dot shows only for a flag that opens to exactly `true`; absent, unreadable (tampered or
        // non-canonical) and false all store false. Read from THIS response only, so neither a failed avatar download
        // nor an unreadable flag ever changes the name, about or avatar, and neither changes the other.
        let allowsScreenshots = response.flagsCiphertext.flatMap {
            ProfileCipher.openFlags($0, profileKey: key)
        } ?? false
        let recorded = try? peers.recordFetch(
            aci: fetch.aci,
            key: key,
            profile: FetchedProfile(
                name: ProfileName(rawName),
                about: about,
                avatar: avatar.jpeg,
                version: avatar.version,
                screenshotsAllowed: allowsScreenshots
            ),
            now: nowMilliseconds
        )
        return recorded == true ? .updated : .skipped
    }

    /// The avatar to store for `response`, and the version token to record with it.
    ///
    /// - No `avatarUrl`: the profile has no avatar (nil), recorded at the response's version.
    /// - The response's `updatedAt` equals the stored `profile_version` and an avatar is stored: that avatar, with NO
    ///   download (MSGR-2.15-IOS — the token is opaque, compared for equality only). A changed token always downloads.
    /// - A download or decryption failure keeps the previously stored avatar AND its previous version, so the next
    ///   fetch tries the download again instead of mistaking the old image for the new profile's.
    private func avatar(
        _ response: ProfileResponse,
        key: Data,
        stored: PeerProfile?
    ) async -> (jpeg: Data?, version: String?) {
        guard let url = response.avatarUrl, let location = URL(string: url) else {
            return (nil, response.updatedAt)
        }
        if let previous = stored?.avatar, stored?.profileVersion == response.updatedAt {
            return (previous, response.updatedAt)
        }
        let sealed = try? await client.downloadAvatar(from: location)
        if let jpeg = sealed.flatMap({ try? ProfileCipher.openAvatar($0, profileKey: key) }) {
            return (jpeg, response.updatedAt)
        }
        return (stored?.avatar, stored?.profileVersion)
    }

    private func recordFailure(_ aci: String) {
        let attempts = ((try? peers.profile(aci: aci))?.fetchAttempts ?? 0) + 1
        let delay = Self.milliseconds(UploadBackoff.delay(afterFailures: attempts))
        _ = try? peers.recordFetchFailure(aci: aci, retryAt: nowMilliseconds + delay)
    }

    /// Worth retrying later: no response, a missing credential, 401, 408, 429 or any 5xx.
    static func isTransient(_ error: MsgrAPIError) -> Bool {
        switch error {
        case .transport, .missingCredential, .unauthorized, .rateLimited: true
        case let .http(status, _): status == 408 || status >= 500
        default: false
        }
    }

    private var nowMilliseconds: Int64 {
        Int64(clamping: clock.nowMilliseconds)
    }

    static func milliseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    }
}
