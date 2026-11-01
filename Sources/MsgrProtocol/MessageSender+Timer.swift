import Foundation
import MsgrCore
import MsgrStorage

/// Disappearing messages (MSGR-5.3-IOS): changing a conversation's timer.
public extension MessageSender {
    /// Sets `conversationID`'s disappearing-message timer to `seconds` (0 = Off): stores it with the system row
    /// "You set disappearing messages to …" (or "You turned off disappearing messages") in one transaction, then
    /// submits `{"v":1,"kind":"timerUpdate","timestamp":…,"expireTimerSeconds":…}` to every device of the peer, which
    /// applies the same timer and shows "<Name> set disappearing messages to …". Returns the system row's id.
    ///
    /// The local change is kept when the submission fails (the timer is this device's setting; the next change or text
    /// carries it again), and the failure is thrown so the screen can say so.
    ///
    /// MSGR-5.7-IOS: a timer change is a message to the peer, so a pending request or a blocked chat refuses it
    /// (`.conversationNotAccepted`) before anything is written or sent.
    @discardableResult
    func sendTimerUpdate(conversationID: String, seconds: Int) async throws(MessageSendFailure) -> String {
        let value = DisappearingTimer.normalized(seconds)
        let recipient = try acceptedRecipient(conversationID)
        let timestamp = nextTimestamp()
        let id = try storage {
            try messages.setLocalTimer(conversationID: conversationID, seconds: value, timestamp: timestamp)
        }
        let document = ContentDocument.timerUpdate(timestamp: timestamp, expireTimerSeconds: value)
        try await submit(document, timestamp: timestamp, to: recipient)
        // MSGR-7.5-IOS: an EXPLICIT change (0 = stop) reaches the account's other devices as a `sentSync` of the
        // `timerUpdate`; a message expiring never does (each device runs its own countdown).
        await syncSent(document, to: recipient, timestamp: timestamp)
        return id
    }
}
