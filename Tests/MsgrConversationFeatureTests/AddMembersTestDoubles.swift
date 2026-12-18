import Foundation
@testable import MsgrConversationFeature
import MsgrStorage

/// The artboard's people (design/msgr/AddMembers.dc.html) against a fixed clock.
enum AddMembersPeople {
    /// Wednesday 7 October 2026, 14:07 UTC.
    static let now = Date(timeIntervalSince1970: 1_791_382_020)

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        calendar.firstWeekday = 1
        return calendar
    }

    static func ms(_ secondsBeforeNow: TimeInterval) -> Int64 {
        Int64((now.timeIntervalSince1970 - secondsBeforeNow) * 1000)
    }

    static let recents = [
        AddMemberCandidate(id: "mara", name: "Mara Okafor", lastMessagedAt: ms(3600)),
        AddMemberCandidate(id: "dad", name: "Dad", lastMessagedAt: ms(7200)),
        AddMemberCandidate(id: "jonas", name: "Jonas Reyes", username: "jreyes.42", lastMessagedAt: ms(86400)),
        AddMemberCandidate(id: "priya", name: "Priya Lal", lastMessagedAt: ms(2 * 86400), isMember: true),
        AddMemberCandidate(id: "sofia", name: "Sofia Okafor", lastMessagedAt: ms(9 * 86400)),
    ]

    static let contacts = [
        AddMemberCandidate(id: "amir", name: "Amir Nasser"),
        AddMemberCandidate(id: "jonas", name: "Jonas Reyes", username: "jreyes.42"),
        AddMemberCandidate(id: "mara", name: "Mara Okafor"),
        AddMemberCandidate(id: "priya", name: "Priya Lal", isMember: true),
    ]
}

/// A `GroupManaging` serving `AddMembersPeople` and recording Add members' calls. `holdNextLookup()` parks the next
/// Contacts lookup until `releaseLookup()`, so a test can act while a lookup is in flight (waiting on its arrival,
/// never on a sleep).
final class ScriptedAddGroups: GroupManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var addFailure: (any Error)?
    private let contacts: AddMemberContacts
    private let granted: AddMemberContacts
    private let verifiedHandles: Set<String>
    var verificationSnapshots: (@Sendable (Set<String>) -> AsyncStream<Set<String>>)?
    /// MSGR-33.7-IOS: the handles whose stored "allows screenshots" flag is true, as the store's observation would
    /// publish them; nil publishes nothing.
    var screenshotSnapshots: (@Sendable (Set<String>) -> AsyncStream<Set<String>>)?
    private var holdsNextLookup = false
    private var lookupParked = false
    private var heldLookup: CheckedContinuation<Void, Never>?
    private var arrivalWaiter: CheckedContinuation<Void, Never>?

    /// The names the scripted group's row names them by: the artboard's, except `rowNames` overrides.
    var rowNames: [String: String] = [:]

    init(
        contacts: AddMemberContacts = .matched(AddMembersPeople.contacts),
        granted: AddMemberContacts = .matched(AddMembersPeople.contacts),
        verifiedHandles: Set<String> = []
    ) {
        self.contacts = contacts
        self.granted = granted
        self.verifiedHandles = verifiedHandles
    }

    var calls: [String] {
        lock.withLock { recorded }
    }

    /// The Contacts lookups made so far.
    var lookups: Int {
        calls.filter { $0 == "contacts" }.count
    }

    /// The NEXT add throws `error`.
    func failAdd(with error: any Error) {
        lock.withLock { addFailure = error }
    }

    /// Parks the NEXT Contacts lookup until `releaseLookup()`; later lookups answer at once.
    func holdNextLookup() {
        lock.withLock { holdsNextLookup = true }
    }

    /// Returns once the held lookup has arrived and is parked.
    func lookupArrived() async {
        await withCheckedContinuation { (arrival: CheckedContinuation<Void, Never>) in
            let parked = lock.withLock {
                if !lookupParked {
                    arrivalWaiter = arrival
                }
                return lookupParked
            }
            if parked {
                arrival.resume()
            }
        }
    }

    /// Lets the held lookup answer.
    func releaseLookup() {
        let held = lock.withLock {
            defer { heldLookup = nil }
            return heldLookup
        }
        held?.resume()
    }

    private func record(_ call: String) {
        lock.withLock { recorded.append(call) }
    }

    func observeVerifiedMemberHandles(
        for ids: Set<String>,
        _ update: @MainActor @Sendable (Set<String>) -> Void
    ) async {
        if let verificationSnapshots {
            for await handles in verificationSnapshots(ids) {
                await update(handles)
            }
            return
        }
        await update(verifiedHandles.intersection(ids))
    }

    func observeScreenshotsAllowedHandles(
        for ids: Set<String>,
        _ update: @MainActor @Sendable (Set<String>) -> Void
    ) async {
        guard let screenshotSnapshots else { return }
        for await handles in screenshotSnapshots(ids) {
            await update(handles)
        }
    }

    func addMemberCandidates(conversationID _: String) async throws -> AddMemberCandidates {
        record("candidates")
        return AddMemberCandidates(recents: AddMembersPeople.recents, contacts: contacts)
    }

    func requestContactsAccess(conversationID _: String) async -> AddMemberContacts {
        record("contacts")
        let hold = lock.withLock {
            defer { holdsNextLookup = false }
            return holdsNextLookup
        }
        if hold {
            await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
                let arrival = lock.withLock {
                    heldLookup = held
                    lookupParked = true
                    defer { arrivalWaiter = nil }
                    return arrivalWaiter
                }
                arrival?.resume()
            }
        }
        return granted
    }

    func openContactsSettings() async {
        record("settings")
    }

    func addMembers(_ memberIDs: [String], conversationID: String) async throws -> [String] {
        record("add \(memberIDs.joined(separator: ",")) \(conversationID)")
        let failure: (any Error)? = lock.withLock {
            defer { addFailure = nil }
            return addFailure
        }
        if let failure {
            throw failure
        }
        let people = AddMembersPeople.recents + AddMembersPeople.contacts
        return memberIDs.map { id in rowNames[id] ?? people.first { $0.id == id }?.name ?? "Unknown" }
    }

    func groupInfo(conversationID _: String) async throws -> GroupInfo {
        GroupInfoFixture.info
    }

    func setPermission(_: GroupPermissionKind, to _: GroupAccess, conversationID _: String) async throws {}
    func setInviteLink(enabled _: Bool, conversationID _: String) async throws {}
    func setInviteApproval(_: Bool, conversationID _: String) async throws {}
    func setBlockScreenshotters(_: Bool, conversationID _: String) async throws {}
    func approve(memberID _: String, conversationID _: String) async throws {}
    func reject(memberID _: String, conversationID _: String) async throws {}
    func setTimer(seconds _: Int, conversationID _: String) async throws {}
    func rename(name _: String, description _: String, conversationID _: String) async throws {}
    func leave(conversationID _: String) async throws {}
    func disband(conversationID _: String) async throws {}

    func memberNames(conversationID _: String) async throws -> [String] {
        []
    }

    func search(conversationID _: String, query _: String) async throws -> [GroupMessageMatch] {
        []
    }

    func mentions(conversationID _: String) async throws -> [GroupMessageMatch] {
        []
    }
}

/// Records every request any default-configured `URLSession` in this process starts while running (registered as a
/// global `URLProtocol`), answering each with an empty 200 so nothing leaves the machine.
final class RequestRecorder: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded = 0
    private nonisolated(unsafe) static var running = false

    var count: Int {
        Self.lock.withLock { Self.recorded }
    }

    static func start() throws -> RequestRecorder {
        let started = lock.withLock {
            guard !running else { return false }
            running = true
            recorded = 0
            return true
        }
        guard started else { throw URLError(.resourceUnavailable) }
        URLProtocol.registerClass(RequestRecorder.self)
        guard let url = URL(string: "https://recorder.invalid/") else { throw URLError(.badURL) }
        return RequestRecorder(request: URLRequest(url: url), cachedResponse: nil, client: nil)
    }

    func stop() {
        URLProtocol.unregisterClass(RequestRecorder.self)
        Self.lock.withLock { Self.running = false }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        lock.withLock { running }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.withLock { Self.recorded += 1 }
        let response = request.url.flatMap {
            HTTPURLResponse(url: $0, statusCode: 200, httpVersion: nil, headerFields: nil)
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
