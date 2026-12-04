import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrCore
import MsgrSettingsFeature

/// MSGR-31.12-IOS test doubles for the camera's QR actions.
enum CameraQRDoubles {
    static let base = URL(string: "https://msgr.example") ?? URL(fileURLWithPath: "/")

    /// The real `CameraQRActions` over the given (or recording) parts.
    @MainActor
    static func actions(
        naming: any CameraQRNaming = RecordingNaming(),
        makeLinkedDevices: LinkedDevicesFactory? = nil,
        openContact: @escaping @MainActor (Username) async -> UsernameLookupOutcome = { _ in .failed },
        groupInvites: any GroupInviteJoining = StubJoining(.pending),
        safetyNumbers: any SafetyNumberScanning = StubSafetyScanning(.noMatch),
        pasteboard: any UsernamePasteboard = RecordingPasteboard()
    ) -> CameraQRActions {
        CameraQRActions(
            base: base,
            naming: naming,
            makeLinkedDevices: makeLinkedDevices,
            openContact: openContact,
            makeConversation: nil,
            groupInvites: groupInvites,
            safetyNumbers: safetyNumbers,
            pasteboard: pasteboard
        )
    }
}

/// Names every username / group it is asked about, counting the asks.
final class RecordingNaming: CameraQRNaming, @unchecked Sendable {
    private let lock = NSLock()
    private var asks: [String] = []

    var calls: [String] {
        lock.withLock { asks }
    }

    func contactName(for username: Username) async -> String? {
        lock.withLock { asks.append("contact \(username.value)") }
        return "Mara Okafor"
    }

    func groupName(linkId: String) async -> String? {
        lock.withLock { asks.append("group \(linkId)") }
        return "Tenants Union"
    }
}

/// The pasteboard as Copy sees it.
final class RecordingPasteboard: UsernamePasteboard, @unchecked Sendable {
    struct Copy: Equatable {
        let text: String
        let expiresAfter: TimeInterval
        let localOnly: Bool
    }

    private let lock = NSLock()
    private var copied: [Copy] = []

    var copies: [Copy] {
        lock.withLock { copied }
    }

    func copy(_ link: String, expiresAfter: TimeInterval, localOnly: Bool) {
        lock.withLock { copied.append(Copy(text: link, expiresAfter: expiresAfter, localOnly: localOnly)) }
    }
}

/// A join lookup answering `result`, counting the joins.
final class StubJoining: GroupInviteJoining, @unchecked Sendable {
    private let lock = NSLock()
    private let result: GroupInviteJoinResult
    private var joined: [String] = []

    init(_ result: GroupInviteJoinResult) {
        self.result = result
    }

    var joins: [String] {
        lock.withLock { joined }
    }

    func join(linkId: String) async -> GroupInviteJoinResult {
        lock.withLock { joined.append(linkId) }
        return result
    }
}

/// A safety number comparison answering `result`, counting the compares.
final class StubSafetyScanning: SafetyNumberScanning, @unchecked Sendable {
    private let lock = NSLock()
    private let result: CameraSafetyNumberResult
    private var scans: [Data] = []

    init(_ result: CameraSafetyNumberResult) {
        self.result = result
    }

    var scanned: [Data] {
        lock.withLock { scans }
    }

    func match(scanned: Data) async -> CameraSafetyNumberResult {
        lock.withLock { scans.append(scanned) }
        return result
    }
}

/// A URL protocol that fails ANY request it is asked to load (AC3's "no network request is made") and records it, so
/// a test asserts the record is empty. Registered globally for the shared session and installed in every client a
/// test builds.
final class FailingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var started: [URL] = []

    static var requests: [URL] {
        lock.withLock { started }
    }

    static func reset() {
        lock.withLock { started = [] }
    }

    /// A registered device's client whose every request goes through this protocol.
    static func client(
        credential: DeviceCredential? = DeviceCredential(
            aci: "00000000-0000-4000-8000-000000000001", deviceId: 1, password: "pw"
        )
    ) -> MsgrClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingURLProtocol.self]
        return MsgrClient(
            baseURL: CameraQRDoubles.base, credential: credential, session: URLSession(configuration: configuration)
        )
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url ?? CameraQRDoubles.base
        Self.lock.withLock { Self.started.append(url) }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
