import Foundation
import MsgrDesign
import Observation

/// Find contacts' state (MSGR-2.9-IOS), macOS-buildable so every permission path is pinned by `swift test`.
///
/// Invariants:
/// - The Contacts prompt appears ONLY from `continueWithContacts()` — a tap on this screen — and only while access is
///   `.notDetermined`; opening the screen (or launching the app) never prompts.
/// - Denied or restricted access offers Open Settings with copy that never claims a prompt will appear, performs no
///   discovery and no network request; messaging stays usable.
/// - Limited access discovers only the contacts the user shared (the seam reads only those) and says so.
/// - Choosing a match opens (creating when needed) the direct conversation through the injected `open`, handing it the
///   contact's address-book name (`DiscoveredContact.contactName`, never the picker placeholder) so the conversation is
///   named by it when no profile name or username is known (MSGR-2.12-IOS).
@MainActor
@Observable
public final class FindContactsModel {
    public enum Phase: Equatable, Sendable {
        /// Reading the permission.
        case checking
        /// Not asked yet: explain, then ask on Continue.
        case needsPermission
        /// Denied or restricted: only the Settings app can change it.
        case blocked(ContactsAccess)
        case searching
        /// The matches (possibly none).
        case results([DiscoveredContact])
        case failed(ContactDiscoveryFailure)
    }

    public private(set) var phase: Phase = .checking
    /// True when only a user-picked subset of contacts is readable (iOS 18 limited access).
    public private(set) var isLimited = false

    @ObservationIgnored private let discovering: any ContactDiscovering
    @ObservationIgnored private let openSettingsApp: @MainActor () -> Void
    @ObservationIgnored private let open: @MainActor (String, String?) -> String?

    /// `open` opens the direct conversation for an aci, remembering the contact's name (nil when it has none) as the
    /// fallback name, and returns its id (nil on failure).
    public init(
        discovering: any ContactDiscovering,
        openSettings: @escaping @MainActor () -> Void,
        open: @escaping @MainActor (_ aci: String, _ contactName: String?) -> String?
    ) {
        self.discovering = discovering
        openSettingsApp = openSettings
        self.open = open
    }

    /// Nil until the store supplies a snapshot, or while a failed read is being retried.
    private var verifiedPeers: Set<String>?

    func isVerified(_ contact: DiscoveredContact) -> Bool? {
        verifiedPeers?.contains(contact.aci.lowercased())
    }

    /// MSGR-33.7-IOS: the matches whose stored "allows screenshots" flag is true, as last observed.
    private var screenshotsAllowedPeers: Set<String> = []

    /// Whether `contact`'s avatar draws the screenshot warning dot.
    func allowsScreenshots(_ contact: DiscoveredContact) -> Bool {
        screenshotsAllowedPeers.contains(contact.aci.lowercased())
    }

    /// What VoiceOver reads for `contact`'s row: the verification mark, the name, then ". Allows screenshots" while
    /// its dot shows — the row's Button label replaces the dot's own element.
    func rowAccessibilityLabel(_ contact: DiscoveredContact) -> String {
        let mark = isVerified(contact) == true ? "Safety number verified" : "No verification mark"
        let label = "\(mark). Contact name, \(contact.displayName)"
        return allowsScreenshots(contact) ? "\(label). \(MsgrScreenshotWarningDot.label)" : label
    }

    /// MSGR-33.7-IOS: follows the matches' stored flag while the results show (the screen's `.task(id: phase)`), so a
    /// change redraws the dot without reopening the screen. Unreadable is no dot, never a guess.
    func observeScreenshotFlags() async {
        guard case let .results(matches) = phase, !matches.isEmpty else { return }
        let candidates = Set(matches.map { $0.aci.lowercased() })
        do {
            for try await peers in try await discovering.screenshotsAllowedACIs(in: candidates) {
                guard !Task.isCancelled else { return }
                screenshotsAllowedPeers = peers
            }
        } catch {
            guard !Task.isCancelled else { return }
            screenshotsAllowedPeers = []
        }
    }

    func observeVerification() async {
        guard case let .results(matches) = phase, !matches.isEmpty else { return }
        let candidates = Set(matches.map { $0.aci.lowercased() })
        var retryDelay = Duration.milliseconds(250)
        while !Task.isCancelled {
            do {
                for try await peers in try await discovering.verifiedContactACIs(in: candidates) {
                    guard !Task.isCancelled else { return }
                    verifiedPeers = peers
                    retryDelay = .milliseconds(250)
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                verifiedPeers = nil
                do {
                    try await Task.sleep(for: retryDelay)
                } catch { return }
                retryDelay = min(retryDelay * 2, .seconds(4))
            }
        }
    }

    /// What the screen explains.
    public var explanation: String {
        switch phase {
        case .checking, .searching:
            "Looking for your contacts on msgr…"
        case .needsPermission:
            "msgr can check which of your contacts use msgr. Their numbers are scrambled on this phone before "
                + "anything is sent, and names never leave it."
        case .blocked(.restricted):
            "Contacts access is restricted on this phone, so msgr cannot look for your contacts. You can still "
                + "message anyone by username."
        case .blocked:
            "msgr does not have access to your contacts. To find them, allow Contacts for msgr in the Settings "
                + "app. You can still message anyone by username."
        case let .results(found) where found.isEmpty:
            isLimited ? "None of the contacts you shared with msgr use it yet."
                : "None of your contacts use msgr yet."
        case .results:
            isLimited ? "From the contacts you shared with msgr." : "Your contacts on msgr."
        case .failed(.rateLimited):
            "msgr has looked up many numbers today. Try again later."
        case .failed:
            "Could not look for your contacts. Check your connection and try again."
        }
    }

    /// Whether the screen offers Open Settings (blocked access, or limited access to share more).
    public var offersSettings: Bool {
        if case .blocked = phase {
            return true
        }
        return isLimited
    }

    /// Reads the permission (the screen's `.task`) and discovers when allowed. Never prompts.
    public func start() async {
        verifiedPeers = nil
        screenshotsAllowedPeers = []
        phase = .checking
        await proceed(with: discovering.access())
    }

    /// Continue on the explanation: the one place the Contacts prompt is shown.
    public func continueWithContacts() async {
        guard phase == .needsPermission else { return }
        await proceed(with: discovering.requestAccess())
    }

    public func openSettings() {
        openSettingsApp()
    }

    /// Opens the conversation with `contact`, passing its address-book name (never the picker placeholder); its id,
    /// or nil.
    public func choose(_ contact: DiscoveredContact) -> String? {
        open(contact.aci, contact.contactName)
    }

    private func proceed(with access: ContactsAccess) async {
        isLimited = access == .limited
        switch access {
        case .notDetermined:
            phase = .needsPermission
        case .denied, .restricted:
            phase = .blocked(access)
        case .limited, .authorized:
            phase = .searching
            do throws(ContactDiscoveryFailure) {
                let found = try await discovering.discover()
                phase = .results(found.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                        == .orderedAscending
                })
            } catch {
                phase = .failed(error)
            }
        }
    }
}
