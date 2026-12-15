import Foundation
import MsgrStorage

/// The send half of lock feedback (MSGR-33.16-IOS, docs/content-schema.md "Lock feedback").
public extension MessageSender {
    /// Tells each peer whose chat's lock state on this device changed since the last report: for every
    /// `pendingScreenshotLockReports` chat it submits
    /// `{"kind":"screenshotLock","locked":…,"timestamp":…,"v":1}` to the PEER's devices only, then records it.
    ///
    /// - It is never a `sentSync`, never goes to this account's other devices, and never takes a group path: a lock
    ///   state is a fact about THIS device, and the pending query lists accepted, unblocked, direct chats only.
    /// - The timestamp is the sender's next one, and always later than the chat's last report, so the receiver's
    ///   newest-wins rule sees it as newer.
    /// - A chat is recorded as reported only after the relay accepted it (2xx); a failed one stays pending (the next
    ///   state change or foreground pass retries it) and the others still go. The first failure is thrown.
    ///
    /// Returns how many reports were sent. A chat that stopped being accepted since the read is skipped, not an error.
    @discardableResult
    func reportScreenshotLocks() async throws(MessageSendFailure) -> Int {
        let pending = try storage { try messages.pendingScreenshotLockReports() }
        var sent = 0
        var firstFailure: MessageSendFailure?
        for report in pending {
            switch await sendScreenshotLock(report) {
            case nil:
                sent += 1
            case .conversationNotAccepted?, .conversationNotFound?:
                continue
            case let failure?:
                firstFailure = firstFailure ?? failure
            }
        }
        if let firstFailure {
            throw firstFailure
        }
        return sent
    }
}

extension MessageSender {
    /// One chat's report; nil when it was sent and recorded.
    private func sendScreenshotLock(_ report: ScreenshotLockReport) async -> MessageSendFailure? {
        do {
            let recipient = try acceptedRecipient(report.conversationID)
            let timestamp = max(nextTimestamp(), report.lastSentAt + 1)
            let document = ContentDocument.screenshotLock(locked: report.locked, timestamp: timestamp)
            try await submit(document, timestamp: timestamp, to: recipient)
            try storage {
                try messages.recordScreenshotLockSent(
                    conversationID: report.conversationID, locked: report.locked, timestamp: timestamp
                )
            }
            return nil
        } catch {
            return error
        }
    }
}
