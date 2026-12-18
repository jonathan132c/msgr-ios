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
        let parts = Parts(
            profiles: profiles,
            peers: peers,
            manager: ProfileManager(
                profiles: profiles,
                client: client,
                flags: Self.flagRole(for: credential, preferences: PreferencesStore(database: opened))
            ),
            refresher: ProfileRefresher(peers: peers, client: client),
            discoverability: DiscoverabilitySync(preferences: PreferencesStore(database: opened), client: client)
        )
        built = (credential.aci, parts)
        return parts
    }

    /// MSGR-33.7-IOS: whether this device publishes the account's screenshot flag. Re-derived from the stored
    /// credential's device id — device 1 is the primary; every linked device (an iPad's id is always >= 2,
    /// MSGR-32.2-IOS) never writes it — never from the idiom or a layout. A primary reads its flag from its own Block
    /// screenshots setting (allowed = the setting is OFF) on every publish.
    static func flagRole(for credential: DeviceCredential, preferences: PreferencesStore) -> ProfileFlagRole {
        guard credential.deviceId == 1 else { return .linked }
        return .primary { try !(preferences.read().blockScreenshots) }
    }

    /// MSGR-33.7-IOS: whether the user's OWN avatar (Settings > Profile) draws the warning dot. On the primary it is
    /// the flag that device publishes — its stored Block screenshots is off; on a linked device, the account's flag as
    /// a fetch stored it for this aci, if ever — observed, so the open Profile screen follows a change. Unreadable is
    /// false: never a guess.
    func ownScreenshotsAllowedUpdates(
        for credential: DeviceCredential
    ) throws -> AsyncThrowingStream<Bool, any Error> {
        let opened = try database.database()
        guard credential.deviceId == 1 else {
            return try PeerProfileStore(database: opened).screenshotsAllowedUpdates(aci: credential.aci)
        }
        return PreferencesStore(database: opened).screenshotsAllowedUpdates()
    }

    /// The account's profile key for `MessageSender` to attach to every outgoing text; nil while it cannot be read.
    func localProfileKey(for credential: DeviceCredential) -> Data? {
        try? parts(for: credential).profiles.localProfileKey()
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

    func screenshotsAllowedUpdates() async throws -> AsyncThrowingStream<Bool, any Error> {
        try hub.ownScreenshotsAllowedUpdates(for: credential)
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
