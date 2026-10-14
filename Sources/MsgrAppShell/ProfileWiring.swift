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
    private var built: (aci: String, parts: Parts)?

    /// `session` is the client's transport (`.shared` in the app; tests route it through a stub).
    init(database: LaunchDatabase, baseURL: URL, session: URLSession = .shared) {
        self.database = database
        self.baseURL = baseURL
        self.session = session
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
        let parts = Parts(
            profiles: profiles,
            peers: peers,
            manager: ProfileManager(profiles: profiles, client: client),
            refresher: ProfileRefresher(peers: peers, client: client),
            discoverability: DiscoverabilitySync(preferences: PreferencesStore(database: opened), client: client)
        )
        built = (credential.aci, parts)
        return parts
    }

    /// The account's profile key for `MessageSender` to attach to every outgoing text; nil while it cannot be read.
    func localProfileKey(for credential: DeviceCredential) -> Data? {
        try? parts(for: credential).profiles.localProfileKey()
    }
}

/// Re-sends "Who can find me by number" until the server has it (MSGR-2.9-IOS): reads the stored choice when it is
/// not marked synced, sends `PUT /accounts/discoverability {byNumber}` and marks it synced only after a 2xx. Run on
/// every foreground, so a change made offline (or a fresh install's default) reaches the server.
struct DiscoverabilitySync: Sendable {
    let preferences: PreferencesStore
    let client: MsgrClient

    /// True when nothing is owed afterwards.
    @discardableResult
    func syncIfNeeded() async -> Bool {
        guard let pending = try? preferences.pendingDiscoverability() else { return true }
        do {
            try await client.setDiscoverability(byNumber: pending.isDiscoverable)
        } catch {
            return false
        }
        _ = try? preferences.markDiscoverabilitySynced(pending)
        return true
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

    func save(_ profile: EditableProfile) async throws(ProfileEditFailure) -> ProfileSaveResult {
        let manager: ProfileManager
        do {
            manager = try hub.parts(for: credential).manager
        } catch {
            throw .couldNotSave
        }
        do throws(ProfileFailure) {
            try await manager.save(
                name: ProfileName(profile.name),
                about: ProfileAbout(profile.about) ?? .empty,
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
