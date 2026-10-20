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

    /// Installs the process's peer-connection factory (the first non-nil one wins).
    public static func install(_ factory: (any PeerConnectionFactory)?) {
        guard let factory else { return }
        slot.install(factory)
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

        var factory: (any PeerConnectionFactory)? {
            lock.withLock { installed }
        }

        var video: CallVideoSurface? {
            lock.withLock { installedVideo }
        }

        func install(_ factory: any PeerConnectionFactory) {
            lock.withLock {
                if installed == nil {
                    installed = factory
                }
            }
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
    private let build: @Sendable () throws -> Parts

    init(build: @escaping @Sendable () throws -> Parts) {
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
final class CallStack: Sendable {
    let coordinator: CallCoordinator
    let signaling: LazyCallSignaling

    init(coordinator: CallCoordinator, signaling: LazyCallSignaling) {
        self.coordinator = coordinator
        self.signaling = signaling
    }

    private static let registry = Registry()

    /// The stack for `key` (the credential), built by `make` the first time.
    static func shared(key: String, make: () -> CallStack) -> CallStack {
        registry.stack(key: key, make: make)
    }

    static func remove(coordinator: CallCoordinator) {
        registry.remove(coordinator: coordinator)
    }

    /// `@unchecked Sendable`: the lock guards the one mutable slot.
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var current: (key: String, stack: CallStack)?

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
            let signaling = LazyCallSignaling {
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
            }
            let configuration = Self.callConfiguration(
                turn: TurnCredentialCache(client: client),
                preferences: preferences
            )
            let coordinator = CallCoordinator(
                signaling: signaling,
                peers: CallMedia.factory,
                configuration: configuration,
                camera: LiveCameraAuthorizer()
            )
            return CallStack(coordinator: coordinator, signaling: signaling)
        }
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
        let presentation = CallPresentation(
            coordinator: stack.coordinator,
            resolvePeer: { conversationID in try await signaling.callPeer(conversationID: conversationID) },
            describePeer: { aci in signaling.describe(aci: aci) },
            videoSurface: CallMedia.videoSurface
        )
        CallPresentation.current = presentation
        return presentation
    }
}
