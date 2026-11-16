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

    /// True once a wake in progress admitted a notification (MSGR-4.24-IOS: an alert wake's later banners are silent).
    var hasNotifiedInWake: Bool {
        wakes > 0 && !notified.isEmpty
    }

    /// Whether `title` could notify now, without reserving it or consuming the wake's first sound. Call `admits`
    /// again after any suspended preparation: another notification may have admitted the title meanwhile.
    func wouldAdmit(_ title: String) -> Bool {
        wakes == 0 || !notified.contains(title)
    }

    /// Whether a notification for `title` should be posted now, recording it when inside a wake.
    mutating func admits(_ title: String) -> Bool {
        guard wakes > 0 else { return true }
        return notified.insert(title).inserted
    }
}
