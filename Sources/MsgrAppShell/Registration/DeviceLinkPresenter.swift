/// Every string of the iPad link screen (MSGR-32.2-IOS). The title, steps, note, "Waiting for your phone" and "Show a
/// new code" are design/msgr/DesktopLink.dc.html's copy with "computer" read as "iPad", as the ticket asks; the
/// device-limit line is the ticket's. The artboard has no copy for the other failures, so theirs stays minimal.
enum DeviceLinkPresenter {
    static let title = "Link this iPad to your phone"
    static let body = "Your account lives on your phone. Scanning the code lets this iPad send and read your chats, "
        + "with the same encryption."
    static let steps = [
        "Open the app on your phone",
        "Go to Settings, then Linked devices",
        "Tap Link a new device and scan this code",
    ]
    static let note = "Up to 5 devices can be linked. You can unlink this one from your phone at any time, and it "
        + "unlinks itself after 45 days without use."
    static let waiting = "Waiting for your phone"
    static let newCode = "Show a new code"
    static let qrLabel = "Linking code"

    /// The line under the QR for `state`.
    static func status(_ state: DeviceLinkState) -> String {
        switch state {
        case .connecting: "Getting a code…"
        case .showing: waiting
        case .linking: "Linking…"
        case .readyForInitialSync: "Linked"
        case let .failed(reason): failure(reason)
        }
    }

    /// The failure line `state` shows, or nil while it is not a failure — what VoiceOver is told when linking fails
    /// (through `RegistrationAnnouncement.failure`, so only a newly shown line is announced).
    static func failureLine(_ state: DeviceLinkState) -> String? {
        guard case let .failed(reason) = state else { return nil }
        return failure(reason)
    }

    /// The failure line (shown under `device-link-error`).
    static func failure(_ reason: DeviceLinkFailureReason) -> String {
        switch reason {
        case .deviceLimit: "This account already has 5 linked devices"
        case .expired: "This code expired. Show a new code to try again."
        case .network: "Couldn't reach msgr. Check your connection, then show a new code."
        case .refused: "That code didn't work. Show a new code and scan it again."
        case .incomplete: "Linking didn't finish, and this iPad couldn't fully undo it. Show a new code to try again."
        }
    }
}
