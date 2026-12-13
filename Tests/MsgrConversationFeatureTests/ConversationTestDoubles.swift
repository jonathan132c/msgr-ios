import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// A `ConversationMessaging` that records every call; a test waits on the recorded call (bounded), never a sleep.
final class RecordingMessaging: ConversationMessaging, @unchecked Sendable {
    enum Call: Hashable {
        case text(body: String, quoteMessageID: String?)
        case viewed
        case typing(TypingAction)
        case resetSecureSession(conversationID: String)
        case reaction(messageID: String, emoji: String, remove: Bool)
        case edit(messageID: String, body: String)
        case pin(messageID: String, unpin: Bool)
        case accept
        case block
        case unblock
        case report
        case attachment(AttachmentDraft)
        case setTimer(conversationID: String, seconds: Int)
        case retryAttachment(messageID: String, position: Int)
        case voiceCall(conversationID: String)
        case videoCall(conversationID: String)
        case setMuted(conversationID: String, muted: Bool)
        case setNickname(conversationID: String, nickname: String?)
        case setChatBackground(conversationID: String, imageData: Data?)
    }

    /// MSGR-29.2-IOS: arms the next `setChatBackground` (RecordingMessaging+ChatBackground) to throw.
    let chatBackgroundFailure = OneShotFailure()
    let chatBackgroundWriteGate = ChatBackgroundWriteGate()
    let screenshotRequirement = ScreenshotRequirementHooks() // MSGR-33.10-IOS (+ScreenshotRequirement)

    /// MSGR-18.5-IOS: makes the next `setNickname` record its call, then throw.
    private var failNextNickname = false

    func failNextSetNickname() {
        lock.withLock { failNextNickname = true }
    }

    /// MSGR-11.141-IOS: holds the next `setNickname` in flight until `releaseSetNickname()` (never a sleep).
    private var holdNextNickname = false
    private var heldNickname: CheckedContinuation<Void, Never>?
    private var nicknameReleasedEarly = false

    func holdNextSetNickname() {
        lock.withLock { holdNextNickname = true }
    }

    /// Lets the held `setNickname` return (resumed outside the lock); a release that arrives before the call
    /// reached its wait lets that call through at once.
    func releaseSetNickname() {
        let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { heldNickname = nil }
            if heldNickname == nil {
                nicknameReleasedEarly = true
            }
            return heldNickname
        }
        held?.resume()
    }

    func setNickname(conversationID: String, nickname: String?) async throws {
        let (fails, holds) = lock.withLock {
            defer {
                failNextNickname = false
                holdNextNickname = false
            }
            return (failNextNickname, holdNextNickname)
        }
        record(.setNickname(conversationID: conversationID, nickname: nickname))
        if holds {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { () -> Bool in
                    if nicknameReleasedEarly {
                        nicknameReleasedEarly = false
                        return true
                    }
                    heldNickname = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        }
        if fails {
            throw SendFailed()
        }
    }

    /// MSGR-18.2-IOS: makes the next `setMuted` record its call, then throw.
    private var failNextMute = false

    func failNextSetMuted() {
        lock.withLock { failNextMute = true }
    }

    func setMuted(conversationID: String, muted: Bool) async throws {
        let fails = lock.withLock {
            defer { failNextMute = false }
            return failNextMute
        }
        record(.setMuted(conversationID: conversationID, muted: muted))
        if fails {
            throw SendFailed()
        }
    }

    /// Thrown by a `sendText` that was told to fail.
    struct SendFailed: Error {}

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var failNextText = false
    /// Optional storage side effect for send-to-observation tests (MSGR-21.2-IOS). Other tests only record the call.
    private let storeSentText: (@Sendable (String, String, String?) async throws -> Void)?
    private var nextAttachmentRefusal: (any Error)?
    /// `fetchPendingAttachments` calls, kept apart from `calls` (every `start()` makes one) so the exact-sequence
    /// assertions on sends and typing stay unaffected.
    private var fetches: [String] = []
    private var fetchWaiters: [XCTestExpectation] = []
    private var waiters: [(condition: ([Call]) -> Bool, expectation: XCTestExpectation)] = []
    /// MSGR-5.13-IOS: the card each `sendText` carried, and the scripted, counting Generate preview.
    private var sentPreviews: [LinkPreviewDraft?] = []
    let linkPreviews = FakeLinkPreviews()
    /// MSGR-4.31-IOS: holds `sendText` in flight until the test releases it, as a success or a throw (SendTextGate).
    let textSends = SendTextGate()

    init(storeSentText: (@Sendable (String, String, String?) async throws -> Void)? = nil) {
        self.storeSentText = storeSentText
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// Fulfils `expectation` as soon as `condition` holds for the recorded calls (now or after a later call).
    func fulfill(_ expectation: XCTestExpectation, when condition: @escaping ([Call]) -> Bool) {
        let holds = lock.withLock {
            if condition(recorded) {
                return true
            }
            waiters.append((condition, expectation))
            return false
        }
        if holds {
            expectation.fulfill()
        }
    }

    /// Makes the next `sendAttachment` record its call, then throw `error`.
    func failNextAttachment(with error: any Error) {
        lock.withLock { nextAttachmentRefusal = error }
    }

    /// Makes the next `sendText` record its call, then throw `SendFailed`.
    func failNextSendText() {
        lock.withLock { failNextText = true }
    }

    func sendText(
        conversationID: String,
        body: String,
        quoteMessageID: String?,
        linkPreview: LinkPreviewDraft?,
        messageID: String?
    ) async throws {
        let fails = lock.withLock {
            defer { failNextText = false }
            sentPreviews.append(linkPreview)
            return failNextText
        }
        record(.text(body: body, quoteMessageID: quoteMessageID))
        let releasedAsFailure = await textSends.pass()
        if fails || releasedAsFailure {
            throw SendFailed()
        }
        try await storeSentText?(conversationID, body, messageID)
    }

    // MARK: Link previews (MSGR-5.13-IOS)

    /// The card each `sendText` carried, in order (nil for a text-only send).
    var sentLinkPreviews: [LinkPreviewDraft?] {
        lock.withLock { sentPreviews }
    }

    func linkPreviewsEnabled() async -> Bool {
        linkPreviews.isEnabled
    }

    func generateLinkPreview(conversationID _: String, url: URL) async throws -> LinkPreviewDraft {
        try await linkPreviews.generate(url)
    }

    func conversationViewed(conversationID _: String) async throws {
        record(.viewed)
    }

    /// The conversation each `sendTyping` named, in order (MSGR-22.2-IOS: a group composer's typing names its group).
    private var typingTargets: [String] = []

    var typingConversationIDs: [String] {
        lock.withLock { typingTargets }
    }

    /// MSGR-11.167-IOS: holds a recorded `stopped` in flight while a test asks it to (TypingStopGate).
    let typingStops = TypingStopGate()

    func sendTyping(_ action: TypingAction, conversationID: String) async throws {
        lock.withLock { typingTargets.append(conversationID) }
        record(.typing(action))
        if action == .stopped {
            await typingStops.pass()
        }
    }

    func resetSecureSession(conversationID: String) async throws {
        record(.resetSecureSession(conversationID: conversationID))
    }

    func sendReaction(conversationID _: String, messageID: String, emoji: String, remove: Bool) async throws {
        record(.reaction(messageID: messageID, emoji: emoji, remove: remove))
    }

    func sendEdit(conversationID _: String, messageID: String, body: String) async throws {
        record(.edit(messageID: messageID, body: body))
    }

    func sendPin(conversationID _: String, messageID: String, unpin: Bool) async throws {
        record(.pin(messageID: messageID, unpin: unpin))
    }

    func acceptRequest(conversationID _: String) async throws {
        record(.accept)
    }

    func block(conversationID _: String) async throws {
        record(.block)
    }

    func unblock(conversationID _: String) async throws {
        record(.unblock)
    }

    func report(conversationID _: String) async throws {
        record(.report)
    }

    func startVoiceCall(conversationID: String) async throws {
        record(.voiceCall(conversationID: conversationID))
    }

    func startVideoCall(conversationID: String) async throws {
        record(.videoCall(conversationID: conversationID))
    }

    func sendAttachment(conversationID _: String, draft: AttachmentDraft) async throws {
        let failure = lock.withLock {
            defer { nextAttachmentRefusal = nil }
            return nextAttachmentRefusal
        }
        record(.attachment(draft))
        if let failure {
            throw failure
        }
    }

    func fetchPendingAttachments(conversationID: String) async {
        let waiters = lock.withLock {
            fetches.append(conversationID)
            defer { fetchWaiters.removeAll() }
            return fetchWaiters
        }
        waiters.forEach { $0.fulfill() }
    }

    func retryAttachment(conversationID _: String, messageID: String, position: Int) async {
        record(.retryAttachment(messageID: messageID, position: position))
    }

    /// The conversations whose pending downloads were requested, in order.
    var pendingFetches: [String] {
        lock.withLock { fetches }
    }

    /// Fulfils `expectation` once a pending-download fetch was requested (now or later).
    func fulfillOnFetch(_ expectation: XCTestExpectation) {
        let already = lock.withLock {
            if !fetches.isEmpty {
                return true
            }
            fetchWaiters.append(expectation)
            return false
        }
        if already {
            expectation.fulfill()
        }
    }

    func setTimer(conversationID: String, seconds: Int) async throws {
        record(.setTimer(conversationID: conversationID, seconds: seconds))
    }

    func record(_ call: Call) {
        let ready = lock.withLock {
            recorded.append(call)
            let calls = recorded
            let ready = waiters.filter { $0.condition(calls) }.map(\.expectation)
            waiters.removeAll { $0.condition(calls) }
            return ready
        }
        ready.forEach { $0.fulfill() }
    }
}

/// A `ConversationAttachmentAccess` over in-memory bytes that records view-once consumption: `openViewOnce` serves
/// `photo` once, consuming it (deleted, recorded) as it does.
final class FakeAttachmentAccess: ConversationAttachmentAccess, @unchecked Sendable {
    struct Missing: Error {}

    private let lock = NSLock()
    private var photo: Data?
    private var consumed: [String] = []
    let bars: [UInt8]

    init(photo: Data? = Data([1, 2, 3]), bars: [UInt8] = Array(repeating: 9, count: 24)) {
        self.photo = photo
        self.bars = bars
    }

    var consumedMessages: [String] {
        lock.withLock { consumed }
    }

    /// MSGR-5.9-IOS: every `imageData` call, as `"<messageID>#<position>"`, in order.
    private var reads: [String] = []
    private var failingReads = 0
    private var readWaiters: [(count: Int, expectation: XCTestExpectation)] = []

    var imageReads: [String] {
        lock.withLock { reads }
    }

    /// Makes the next `count` `imageData` calls record themselves, then throw `Missing`.
    func failNextImageReads(_ count: Int) {
        lock.withLock { failingReads = count }
    }

    /// Fulfils `expectation` once `imageData` was called at least `count` times (now or later).
    func fulfill(_ expectation: XCTestExpectation, whenImageReads count: Int) {
        let already = lock.withLock {
            if reads.count >= count {
                return true
            }
            readWaiters.append((count, expectation))
            return false
        }
        if already {
            expectation.fulfill()
        }
    }

    func imageData(messageID: String, position: Int) async throws -> Data {
        let (result, ready) = lock.withLock { () -> (Data?, [XCTestExpectation]) in
            reads.append("\(messageID)#\(position)")
            let fails = failingReads > 0
            failingReads = max(failingReads - 1, 0)
            let count = reads.count
            let ready = readWaiters.filter { $0.count <= count }.map(\.expectation)
            readWaiters.removeAll { $0.count <= count }
            return (fails ? nil : photo, ready)
        }
        ready.forEach { $0.fulfill() }
        guard let result else { throw Missing() }
        return result
    }

    func openTempFile(messageID _: String, position _: Int) async throws -> URL {
        throw Missing()
    }

    func closeTempFile(_: URL) async {}

    func openViewOnce(messageID: String) async throws -> Data {
        try lock.withLock { () throws -> Data in
            guard let shown = photo else { throw Missing() }
            photo = nil
            consumed.append(messageID)
            return shown
        }
    }

    func waveform(messageID _: String) async throws -> [UInt8] {
        bars
    }
}
