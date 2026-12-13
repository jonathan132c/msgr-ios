import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSettingsFeature
import MsgrStorage

/// The process's private-profile services (MSGR-2.9-IOS) over the ONE shared database: the own profile
/// (`ProfileStore` + `ProfileManager`), peers' profiles (`PeerProfileStore` + `ProfileRefresher`) and the
/// "Who can find me by number" sync, built once per registered credential and shared by live delivery, the
/// conversation screens and the Settings screens — so a refresh started by a drain and one started by opening a
/// conversation join the same `ProfileRefresher` instead of fetching twice.
///
/// Building the parts runs `ProfileStore.ensureLocalProfileKey()`: every registered launch (`AppEnvironment
/// .prepareProfiles`), every registration completion and the first delivery trigger of a background launch create the
/// account's one profile key if it does not exist yet — so an account upgraded from build 8 gets its key on its first
/// launch, without re-registering — and never replace it. A failure (the device is locked, the database cannot open)
/// is not cached; the next caller retries.
///
/// Screenshot flag (MSGR-33.7-IOS): the hub hands the manager the ONE `PrivacyPreferencesCache` as its reader of
/// `!blockScreenshots` (nil while unreadable, so an unreadable setting is never published) and registers exactly one
/// observer per built parts that publishes on every `PrivacyPreferencesCache.blockScreenshotsChanged` of that cache;
/// rebuilding the parts (another account) removes the old observer, and so does the hub's deinit. Without a cache
/// (tests that are not about the flag) the reader is nil and nothing observes. The launch publish needs no trigger of
/// its own: `DeliveryModel.runProfileLifecycle` already calls `uploadIfNeeded`, and the manager starts with the flag
/// owed.
///
/// `@unchecked Sendable` because the lock guards the one mutable slot, the same precedent as `LaunchDatabase`.
final class ProfileHub: @unchecked Sendable {
    /// What a registered credential's profile work goes through.
    struct Parts: Sendable {
        let profiles: ProfileStore
        let peers: PeerProfileStore
        let manager: ProfileManager
        let refresher: ProfileRefresher
        let discoverability: DiscoverabilitySync
    }

    /// How old a peer profile may get before a foreground or an opened conversation re-fetches it.
    static let staleAfter: Duration = .seconds(6 * 3600)

    private let lock = NSLock()
    private let database: LaunchDatabase
    private let baseURL: URL
    private let session: URLSession
    private let preferences: PrivacyPreferencesCache?
    private var built: (aci: String, parts: Parts)?
    private var settingObserver: (any NSObjectProtocol)?

    /// `session` is the client's transport (`.shared` in the app; tests route it through a stub). `preferences` is the
    /// shell's one cache, the source of the screenshot flag the primary device publishes (nil publishes none).
    init(
        database: LaunchDatabase,
        baseURL: URL,
        session: URLSession = .shared,
        preferences: PrivacyPreferencesCache? = nil
    ) {
        self.database = database
        self.baseURL = baseURL
        self.session = session
        self.preferences = preferences
    }

    deinit {
        stopObservingScreenshotSetting()
    }

    /// The stored Block screenshots setting as the flag the primary device publishes (`!blockScreenshots`); nil while
    /// the store cannot be read or when the hub has no cache — never a guessed value.
    var screenshotsAllowed: Bool? {
        preferences?.stored().map { !$0.blockScreenshots }
    }

    /// MSGR-32.8-IOS: drops the built parts, which hold stores over the database the unlink wipe retired; the next
    /// `parts(for:)` (an iPad linked again, even to the same account) builds them over the fresh database.
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        built = nil
    }

    /// The parts for `credential`, building them (and the profile key) on first use.
    func parts(for credential: DeviceCredential) throws(MsgrStorageError) -> Parts {
        lock.lock()
        defer { lock.unlock() }
        if let built, built.aci == credential.aci {
            return built.parts
        }
        let opened = try database.database()
        let profiles = ProfileStore(database: opened)
        try profiles.ensureLocalProfileKey()
        let client = MsgrClient(baseURL: baseURL, credential: credential, session: session)
        let peers = PeerProfileStore(database: opened)
        let preferences = preferences
        let manager = ProfileManager(
            profiles: profiles,
            client: client,
            screenshotsAllowed: { preferences?.stored().map { !$0.blockScreenshots } }
        )
        let parts = Parts(
            profiles: profiles,
            peers: peers,
            manager: manager,
            refresher: ProfileRefresher(peers: peers, client: client),
            discoverability: DiscoverabilitySync(preferences: PreferencesStore(database: opened), client: client)
        )
        built = (credential.aci, parts)
        stopObservingScreenshotSetting()
        settingObserver = observeScreenshotSetting(of: manager)
        return parts
    }

    /// ONE observer per built parts: each content-free change signal of the shell's cache publishes the flag through
    /// the manager (a linked device's manager answers false and sends nothing; a failure stays owed for the next
    /// launch or foreground `uploadIfNeeded`). A block observer, not an async sequence, so it is registered before
    /// `parts(for:)` returns and a change made right after can never be missed; every publish re-reads the CURRENT
    /// setting, so overlapping changes converge on the last one.
    private func observeScreenshotSetting(of manager: ProfileManager) -> (any NSObjectProtocol)? {
        guard let preferences else { return nil }
        return NotificationCenter.default.addObserver(
            forName: PrivacyPreferencesCache.blockScreenshotsChanged,
            object: preferences,
            queue: nil
        ) { _ in
            Task.detached(priority: .utility) { _ = try? await manager.screenshotSettingChanged() }
        }
    }

    /// One element per `PrivacyPreferencesCache.blockScreenshotsChanged` of this hub's cache (MSGR-33.7-IOS), for the
    /// Profile screen's own dot; finishes at once without a cache. Registered before it returns, so a change made
    /// right after is never missed; ending the consuming task removes the observer.
    func screenshotSettingChanges() -> AsyncStream<Void> {
        let preferences = preferences
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard let preferences else {
                continuation.finish()
                return
            }
            let token = ObserverToken(NotificationCenter.default.addObserver(
                forName: PrivacyPreferencesCache.blockScreenshotsChanged,
                object: preferences,
                queue: nil
            ) { _ in
                continuation.yield()
            })
            continuation.onTermination = { _ in NotificationCenter.default.removeObserver(token.observer) }
        }
    }

    private func stopObservingScreenshotSetting() {
        if let settingObserver {
            NotificationCenter.default.removeObserver(settingObserver)
        }
        settingObserver = nil
    }

    /// The account's profile key for `MessageSender` to attach to every outgoing text; nil while it cannot be read.
    func localProfileKey(for credential: DeviceCredential) -> Data? {
        try? parts(for: credential).profiles.localProfileKey()
    }
}

/// A NotificationCenter observer handed to a stream's termination handler; it is only ever passed to
/// `removeObserver`, which is thread-safe.
private final class ObserverToken: @unchecked Sendable {
    let observer: any NSObjectProtocol

    init(_ observer: any NSObjectProtocol) {
        self.observer = observer
    }
}

/// The Profile screen's editing over `ProfileManager` (MSGR-2.9-IOS): the edit is validated by MsgrCore's types,
/// stored, sealed and uploaded; a failed upload is reported as saved locally (it stays owed and is retried on the
/// next foreground).
struct LiveProfileEditor: ProfileEditing {
    let hub: ProfileHub
    let credential: DeviceCredential

    func load() async throws -> EditableProfile {
        let stored = try await hub.parts(for: credential).manager.current()
        return EditableProfile(name: stored?.name ?? "", about: stored?.about ?? "", avatar: stored?.avatar)
    }

    /// MSGR-33.7-IOS: the own avatar's dot is the flag this account publishes — the PRIMARY device's Block screenshots
    /// setting, off. A linked device's own setting is not the account's, so it shows none; neither does an unreadable
    /// one.
    func allowsScreenshots() async -> Bool {
        credential.deviceId == 1 && hub.screenshotsAllowed == true
    }

    /// The same answer, re-read after every successful save that changed Block screenshots (subscribed before the first
    /// read, so a change in between is never lost).
    func observeAllowsScreenshots(_ update: @MainActor @Sendable (Bool) -> Void) async {
        let changes = hub.screenshotSettingChanges()
        await update(allowsScreenshots())
        for await _ in changes {
            guard !Task.isCancelled else { return }
            await update(allowsScreenshots())
        }
    }

    func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
        // Validate the exact plaintext before truncating value types or building services that create a key.
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let about = profile.about.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= ProfileName.maxLength, name.utf8.count <= ProfileCipher.nameBucket,
              !name.contains("\0") else { throw .invalidName }
        guard about.count <= ProfileAbout.maxLength, about.utf8.count <= ProfileCipher.aboutBucket,
              !about.contains("\0") else { throw .invalidAbout }
        let manager: ProfileManager
        do {
            manager = try hub.parts(for: credential).manager
        } catch {
            throw .couldNotSave
        }
        do throws(ProfileFailure) {
            try await manager.save(
                name: ProfileName(name),
                about: ProfileAbout(about) ?? .empty,
                avatar: profile.avatar
            )
            return .uploaded
        } catch .request {
            return .savedLocally
        } catch .tooLarge {
            throw .tooLarge
        } catch {
            throw .couldNotSave
        }
    }
}

extension AppEnvironment {
    /// Creates the account's profile key off the main actor, now: called at every registered launch and when
    /// registration completes, so the key exists before the first text is sent. A DEBUG UI-test launch has no profile
    /// network and skips it.
    func prepareProfiles(credential: DeviceCredential) {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return
            }
        #endif
        let hub = profiles
        Task.detached(priority: .utility) { _ = try? hub.parts(for: credential) }
    }

    /// The Profile screen's model for `credential`; a DEBUG UI-test launch edits a stub that never reaches a server.
    @MainActor
    func makeProfile(credential: DeviceCredential) -> ProfileModel {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return ProfileModel(editor: UITestLaunchMode.ProfileEditor())
            }
        #endif
        return ProfileModel(editor: LiveProfileEditor(hub: profiles, credential: credential))
    }
}
