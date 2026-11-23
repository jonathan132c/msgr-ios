import Foundation

/// Decides which new-text notifications a push wake posts (MSGR-11.16-IOS): a backlog drain stores many texts, and
/// one banner per text would buzz once per message.
///
/// Invariants:
/// - Outside a wake every title is admitted (the socket's background grace notifies per text, as before).
/// - Inside a wake (between `beginWake` and the matching `endWake`, nested wakes counted) a title is admitted only the
///   first time it is seen; the seen set clears when the last wake ends, so the next wake notifies again.
/// - It holds only display titles, which the banner already shows — never a body, an aci or a message id.
struct NewMessageCoalescer: Sendable {
    private var wakes = 0
    private var notified: Set<String> = []

    /// A push wake started.
    mutating func beginWake() {
        wakes += 1
    }

    /// A push wake ended; the last one to end forgets what was notified.
    mutating func endWake() {
        wakes = max(0, wakes - 1)
        if wakes == 0 {
            notified = []
        }
    }

    /// True once a wake in progress admitted a notification (MSGR-4.24-IOS: an alert wake's later banners were silent;
    /// since MSGR-4.27-IOS an alert wake posts no banner, so `DeliveryModel` no longer reads it).
    var hasNotifiedInWake: Bool {
        wakes > 0 && !notified.isEmpty
    }

    /// Whether `title` could notify now, without reserving it or consuming the wake's first sound. Call `admits`
    /// again after any suspended preparation: another notification may have admitted the title meanwhile.
    ///
    /// MSGR-11.97-IOS (the MSGR-4.24-IOS review nit on `DeliveryModel.notifyInBackground`): the nit says a system row
    /// runs the whole new-text lookup inside the drain's FIFO gate before the coalescer can drop it. It does not —
    /// `DeliveryCoordinator.process` releases the envelope lock and the gate before it awaits `onNewText`. A coalesced
    /// titled row now stops right after its title lookup: no extension-notified read and no preview reads (the
    /// privacy settings and the message text). Deliberately kept, because skipping either would change which banner
    /// is posted, and no other behaviour may change:
    /// - the title lookup: the title IS this key;
    /// - the bounded profile wait for an untitled conversation: the key is the FINAL title, so skipping the wait
    ///   would coalesce the row under "Unknown" instead of its sender's name (an untitled row is checked after it).
    /// `admits`, after those suspensions, remains the one authoritative reservation.
    func wouldAdmit(_ title: String) -> Bool {
        wakes == 0 || !notified.contains(title)
    }

    /// Whether a notification for `title` should be posted now, recording it when inside a wake.
    mutating func admits(_ title: String) -> Bool {
        guard wakes > 0 else { return true }
        return notified.insert(title).inserted
    }

    /// MSGR-4.27-IOS: a rejected post announced nothing. Keep a later message eligible for the wake's one banner.
    mutating func cancelAdmission(_ title: String) {
        notified.remove(title)
    }
}
