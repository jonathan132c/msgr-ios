import AVFoundation
import Foundation
import MsgrAPI
import MsgrCallFeature
import MsgrCore
import MsgrDesign
import MsgrProtocol
import MsgrStorage

/// Where call media comes from (MSGR-8.3-IOS). The app target installs the iOS-only MsgrCalls target's WebRTC factory
/// and, for video calls (MSGR-8.4-IOS), its renderers (`ShellView(callMedia:callVideo:)`); SwiftPM never links WebRTC,
/// so without them — `swift test`, previews — a call fails to create its peer connection instead of reaching a media
/// stack that is not there, and a video tile draws initials only.
public enum CallMedia {
    private static let slot = FactorySlot()

    /// Installs the process's peer-connection factory (the first non-nil one wins). When CallKit already owns the audio
    /// session (MSGR-8.5-IOS), a factory that switches call audio is told so at once.
    public static func install(_ factory: (any PeerConnectionFactory)?) {
        guard let factory else { return }
        if slot.install(factory) {
            audio?.useSystemActivation()
        }
    }

    /// MSGR-8.5-IOS: CallKit activates the audio session from now on (the CallKit adapter was installed); the media
    /// stack keeps call audio off until the system's `didActivate`.
    static func useSystemAudioActivation() {
        slot.useSystemAudio()
        audio?.useSystemActivation()
    }

    /// The installed media stack's audio switch (MSGR-8.5-IOS), if it has one.
    static var audio: (any CallAudioSessionControlling)? {
        slot.factory as? any CallAudioSessionControlling
    }

    /// Installs the process's video renderers (the first non-nil one wins).
    public static func install(video: CallVideoSurface?) {
        guard let video else { return }
        slot.install(video: video)
    }

    /// The installed factory, or one that refuses every peer connection.
    static var factory: any PeerConnectionFactory {
        slot.factory ?? UnavailablePeerConnections()
    }

    /// The installed video renderers, if any.
    static var videoSurface: CallVideoSurface? {
        slot.video
    }

    /// `@unchecked Sendable`: the lock guards the mutable slots.
    private final class FactorySlot: @unchecked Sendable {
        private let lock = NSLock()
        private var installed: (any PeerConnectionFactory)?
        private var installedVideo: CallVideoSurface?
        private var systemAudio = false

        var factory: (any PeerConnectionFactory)? {
            lock.withLock { installed }
        }

        var video: CallVideoSurface? {
            lock.withLock { installedVideo }
        }

        /// Installs `factory` unless one is; true when CallKit owns the audio session and `factory` was installed.
        func install(_ factory: any PeerConnectionFactory) -> Bool {
            lock.withLock {
                guard installed == nil else { return false }
                installed = factory
                return systemAudio
            }
        }

        func useSystemAudio() {
            lock.withLock { systemAudio = true }
        }

        func install(video: CallVideoSurface) {
            lock.withLock {
                if installedVideo == nil {
                    installedVideo = video
                }
            }
        }
    }
}

/// Camera access for video calls (MSGR-8.4-IOS), asked in context — when a video call is placed or accepted, or the
/// camera is turned on — never at launch. Already authorized answers at once; not yet determined shows the system
/// prompt (NSCameraUsageDescription, project.yml); denied or restricted is `false`, so the call stays audio-only.
struct LiveCameraAuthorizer: CameraAuthorizing {
    func requestCameraAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            return await AVCaptureDevice.requestAccess(for: .video)
        }
        return status == .authorized
    }
}

/// The installed media stack, looked up when each peer connection is made rather than when the coordinator is built
/// (MSGR-8.5-IOS): a VoIP push or a content-available push can build the call stack before `ShellView` installs the
/// app target's WebRTC factory, and that coordinator must still reach it once it is installed.
struct InstalledPeerConnections: PeerConnectionFactory {
    func makePeerConnection(
        configuration: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        try await CallMedia.factory.makePeerConnection(configuration: configuration, events: events)
    }
}

/// Resolve at use time too: a push-built coordinator must reach media installed later by the app.
struct InstalledCallRingback: CallRingbackPlaying {
    private let resolve: @Sendable () -> any CallRingbackPlaying

    init(resolve: @escaping @Sendable () -> any CallRingbackPlaying = {
        (CallMedia.factory as? any CallRingbackPlaying) ?? UnavailableCallRingback()
    }) {
        self.resolve = resolve
    }

    func start(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) async {
        await resolve().start(callId: callId, video: video, playback: playback)
    }

    func stop(callId: String) async {
        await resolve().stop(callId: callId)
    }
}

/// No media stack in this process: every peer connection is refused.
struct UnavailablePeerConnections: PeerConnectionFactory {
    struct Unavailable: Error {}

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration,
        events _: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        throw Unavailable()
    }
}

/// The calls' `MessageSender` over the shared database, opened on first use (never at launch) and then kept, so a
/// coordinator can exist before the database is readable. A store that cannot be opened refuses the step
/// (`.storage`) and allows no call.
final class LazyCallSignaling: CallSignaling, @unchecked Sendable {
    struct Parts {
        let sender: MessageSender
        let messages: MessageStore
    }

    private let lock = NSLock()
    private var parts: Parts?
    private let lifecycle: @MainActor @Sendable () -> BackgroundDatabaseLifecycle?
    private let build: @Sendable () throws -> Parts

    init(
        lifecycle: @escaping @MainActor @Sendable () -> BackgroundDatabaseLifecycle? = { nil },
        build: @escaping @Sendable () throws -> Parts
    ) {
        self.lifecycle = lifecycle
        self.build = build
    }

    func resolve() throws -> Parts {
        lock.lock()
        defer { lock.unlock() }
        if let parts {
            return parts
        }
        let built = try build()
        parts = built
        return built
    }

    func sendCall(_ call: CallContent, to aci: String) async throws(MessageSendFailure) {
        guard !Task.isCancelled else { throw .network }
        if let lifecycle = await lifecycle() {
            try await CallDatabaseSignaling.send(call, to: aci, lifecycle: lifecycle) {
                try self.resolve().sender
            }
            return
        }
        let sender: MessageSender
        do {
            sender = try resolve().sender
        } catch {
            throw .storage
        }
        try await sender.sendCall(call, to: aci)
    }

    func allowsCall(with aci: String) async -> Bool {
        guard let sender = try? resolve().sender else { return false }
        return sender.allowsCall(with: aci)
    }

    /// The peer of `conversationID` when a call may be placed there; throws otherwise.
    func callPeer(conversationID: String) async throws -> String {
        try await resolve().sender.callPeer(conversationID: conversationID)
    }

    /// `aci`'s on-screen name and tint: its direct conversation's title ("Unknown" without one) and id.
    func describe(aci: String) -> CallPresentation.Peer {
        let summary = try? resolve().messages.directConversationSummary(aci: aci)
        return CallPresentation.Peer(
            name: summary?.title ?? "Unknown",
            tintIndex: AvatarMonogram.tintIndex(for: summary?.id ?? "", count: MsgrColor.avatarTints.count)
        )
    }
}

/// The ONE call coordinator of the process (MSGR-8.3-IOS) and its signaling, shared by live delivery's
/// `EnvelopeProcessor` (incoming steps) and the call presentation (outgoing calls). Built once per credential.
/// MSGR-8.8-IOS: it also keeps the stack's ONE `CallHistoryRecorder`, registered on the coordinator when it was built,
/// so a stack built by a VoIP push records history with no screen up.
final class CallStack: Sendable {
    let coordinator: CallCoordinator
    let signaling: LazyCallSignaling
    let history: CallHistoryRecorder?

    init(coordinator: CallCoordinator, signaling: LazyCallSignaling, history: CallHistoryRecorder? = nil) {
        self.coordinator = coordinator
        self.signaling = signaling
        self.history = history
    }

    private static let registry = Registry()

    /// The stack for `key` (the credential), built by `make` the first time.
    static func shared(key: String, make: () -> CallStack) -> CallStack {
        registry.stack(key: key, make: make)
    }

    static func remove(coordinator: CallCoordinator) {
        registry.remove(coordinator: coordinator)
    }

    /// Whether `coordinator` is the process's current one (not retired by an account teardown) — MSGR-8.5-IOS's
    /// CallKit bridge is rebuilt once it is not.
    static func isCurrent(_ coordinator: CallCoordinator) -> Bool {
        registry.isCurrent(coordinator)
    }

    /// `@unchecked Sendable`: the lock guards the one mutable slot.
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var current: (key: String, stack: CallStack)?

        func isCurrent(_ coordinator: CallCoordinator) -> Bool {
            lock.withLock { current?.stack.coordinator === coordinator }
        }

        func remove(coordinator: CallCoordinator) {
            lock.withLock {
                if current?.stack.coordinator === coordinator {
                    current = nil
                }
            }
        }

        func stack(key: String, make: () -> CallStack) -> CallStack {
            lock.lock()
            defer { lock.unlock() }
            if let current, current.key == key {
                return current.stack
            }
            let stack = make()
            current = (key, stack)
            return stack
        }
    }
}

extension AppEnvironment {
    /// The relay policy and TURN credentials a peer connection is built with: Always relay calls is read from the
    /// persisted preferences EVERY time a call builds its peer connection (before ICE gathering). While the store is
    /// unreadable it fails CLOSED — relay only — so an unknown choice never exposes the device's IP.
    static func callConfiguration(
        turn: TurnCredentialCache,
        preferences: PrivacyPreferencesCache
    ) -> CallCoordinator.ConfigurationSource {
        CallCoordinator.configurationSource(turn: turn) {
            preferences.stored()?.alwaysRelayCalls ?? true
        }
    }

    /// The process's call stack for `credential`: the coordinator over the calls' `MessageSender`, the TURN cache
    /// and the installed media (`CallMedia`).
    func callStack(credential: DeviceCredential) -> CallStack {
        CallStack.shared(key: "\(credential.aci.lowercased()).\(credential.deviceId)") {
            let launchDatabase = database
            let keychain = keychain
            let preferences = preferences
            let hub = profiles
            let transport = attachmentTransport
            let attachmentStore = attachmentStore
            let client = MsgrClient(baseURL: baseURL, credential: credential)
            let signaling = LazyCallSignaling(lifecycle: { DeliveryHub.lifecycle }, build: {
                let opened = try launchDatabase.database()
                let messages = MessageStore(database: opened)
                let sender = MessageSender(
                    store: MsgrSignalProtocolStore(database: opened, keychain: keychain),
                    messages: messages,
                    client: client,
                    preferences: { preferences.current() },
                    localProfileKey: { hub.localProfileKey(for: credential) },
                    transport: transport,
                    attachmentStore: attachmentStore
                )
                return LazyCallSignaling.Parts(sender: sender, messages: messages)
            })
            let configuration = Self.callConfiguration(
                turn: TurnCredentialCache(client: client),
                preferences: preferences
            )
            // MSGR-8.8-IOS: call history writes through the same lazily opened store as the calls' signaling.
            let history = CallHistoryRecorder.make(store: { try signaling.resolve().messages })
            let coordinator = CallCoordinator(
                signaling: signaling,
                peers: InstalledPeerConnections(),
                configuration: configuration,
                camera: LiveCameraAuthorizer(),
                ringback: InstalledCallRingback(),
                observers: [history.observer]
            )
            return CallStack(coordinator: coordinator, signaling: signaling, history: history.recorder)
        }
    }

    /// The Calls tab's call history (MSGR-8.8-IOS) over the shared database, opened on the tab's first appearance. In a
    /// UI-test launch that is the launch's throwaway database, seeded by `-msgr-ui-test-calls history`.
    @MainActor
    func makeCallHistory() -> CallHistoryModel {
        let launchDatabase = database
        return CallHistoryModel(makeStore: { try MessageStore(database: launchDatabase.database()) })
    }

    /// The account's own profile name for the call screen's own tile (MSGR-11.249-IOS): the same local profile the
    /// Stories tab's own initials read; nil without a saved name or when the store cannot be read.
    static func ownProfileName(in database: LaunchDatabase) -> String? {
        try? ProfileStore(database: database.database()).localProfile()?.name
    }

    /// The registered device's call presentation (also `CallPresentation.current`). A DEBUG UI-test launch gets the
    /// fixture's scripted signaling and media instead (`UITestCallFixture`: no network, no WebRTC).
    @MainActor
    func makeCalls(credential: DeviceCredential) -> CallPresentation {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                let fixture = UITestCallFixture.makePresentation(database: database)
                CallPresentation.current = fixture
                return fixture
            }
        #endif
        let stack = callStack(credential: credential)
        let signaling = stack.signaling
        let launchDatabase = database
        let presentation = CallPresentation(
            coordinator: stack.coordinator,
            resolvePeer: { conversationID in try await signaling.callPeer(conversationID: conversationID) },
            describePeer: { aci in signaling.describe(aci: aci) },
            ownProfileName: { Self.ownProfileName(in: launchDatabase) },
            videoSurface: CallMedia.videoSurface
        )
        CallPresentation.current = presentation
        // MSGR-8.5-IOS: CallKit consumes the SAME coordinator's events (a no-op without the iOS adapter).
        _ = CallKitHub.resolve()
        return presentation
    }
}
