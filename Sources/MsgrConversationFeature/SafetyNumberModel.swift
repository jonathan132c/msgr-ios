import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The Verify safety number screen's state (MSGR-2.7-IOS): the 12 digit groups, the QR payload, the verified flag and
/// the last scan's result, all through the `SafetyNumberVerifying` seam (this module never sees an aci or a key).
///
/// Invariants:
/// - A scan only compares: `scanned(text:)` never calls `setVerified`, whatever it finds. Text that is not a
///   `SafetyNumberQRPayload` (another QR code, garbage) is a mismatch without asking the seam.
/// - `setVerified(_:)` writes through the seam, then reloads, so the toggle always shows what storage holds.
/// - Nothing here logs. Every method is `async` and awaited by the view's tasks, so tests await the effect itself.
@Observable
@MainActor
public final class SafetyNumberModel {
    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        /// No identity key has been seen for the peer yet (no message exchanged), so there is no safety number.
        case unavailable
        case failed
    }

    public let conversationID: String
    /// The peer's display name ("Unknown" when untitled), for the explanation line.
    public let name: String
    public private(set) var phase: Phase = .loading
    /// The 12 groups of 5 digits, in reading order; empty until loaded.
    public private(set) var groups: [String] = []
    /// The QR code's text (`SafetyNumberQRPayload.encode` of our scannable fingerprint); "" until loaded.
    public private(set) var qrPayload = ""
    public private(set) var isVerified = false
    /// The last scan's result; nil before the first scan.
    public private(set) var scanResult: SafetyNumberComparison?
    /// The last Mark as verified write failed (the toggle shows the stored value again).
    public private(set) var writeFailed = false

    @ObservationIgnored private let safetyNumbers: any SafetyNumberVerifying

    public init(conversationID: String, name: String, safetyNumbers: any SafetyNumberVerifying) {
        self.conversationID = conversationID
        self.name = name
        self.safetyNumbers = safetyNumbers
    }

    /// Reads the safety number and the verified flag.
    public func load() async {
        do {
            let number = try await safetyNumbers.safetyNumber(conversationID: conversationID)
            groups = number.digits.groups
            qrPayload = SafetyNumberQRPayload.encode(number.scannable)
            isVerified = number.isVerified
            phase = .ready
        } catch MsgrStorageError.remoteIdentityMissing {
            phase = .unavailable
        } catch {
            phase = .failed
        }
    }

    /// The scanner read `text` from a QR code: shows match or mismatch. Never marks the contact verified.
    public func scanned(text: String) async {
        guard let scanned = SafetyNumberQRPayload.decode(text) else {
            scanResult = .mismatch
            return
        }
        do {
            scanResult = try await safetyNumbers.compare(scanned: scanned, conversationID: conversationID)
        } catch {
            scanResult = .mismatch
        }
    }

    /// Clears the match / mismatch banner (a new scan starts).
    public func clearScanResult() {
        scanResult = nil
    }

    /// The Mark as verified toggle.
    public func setVerified(_ verified: Bool) async {
        do {
            try await safetyNumbers.setVerified(verified, conversationID: conversationID)
            writeFailed = false
        } catch {
            writeFailed = true
        }
        await load()
    }
}

/// The Verify screen's copy and its digit layout. Pure.
public enum SafetyNumberPresenter {
    /// Digit groups per line: 12 groups read as 3 lines of 4.
    public static let groupsPerLine = 4
    /// The groups-per-line candidates, widest first (MSGR-11.21-IOS): the view shows the first that fits the tile, so
    /// at large Dynamic Type the grid falls back to 3, 2 or 1 groups per line. Each divides 12.
    public static let lineWidths = [4, 3, 2, 1]
    public static let title = ConversationPresenter.verifySafetyNumberTitle
    public static let scanTitle = "Scan code"
    public static let markVerifiedTitle = "Mark as verified"
    public static let matchText = "Safety numbers match. You can mark this contact as verified."
    public static let mismatchText = "Safety numbers don't match. Make sure you scanned the right code."
    public static let unavailableText = "No safety number yet. Exchange a message first."
    public static let failedText = "The safety number could not be loaded."
    public static let writeFailedText = "Could not save. Try again."
    public static let cameraDeniedText = "Allow camera access in Settings to scan a safety number."

    /// "If the numbers on your device and Mara Okafor's match, your messages are end-to-end encrypted."
    public static func explanation(name: String) -> String {
        "If the numbers on your device and \(name)'s match, your messages are end-to-end encrypted."
    }

    /// The groups as lines of `perLine` (default `groupsPerLine`; anything below 1 is 1).
    public static func lines(_ groups: [String], perLine: Int = groupsPerLine) -> [[String]] {
        let width = max(perLine, 1)
        return stride(from: 0, to: groups.count, by: width).map { start in
            Array(groups[start ..< min(start + width, groups.count)])
        }
    }

    /// What VoiceOver announces when a scan's result appears (MSGR-11.21-IOS): the match or mismatch text for a result
    /// that newly appears or changes, never a cleared one. Scan code clears the result first, so the same result on a
    /// second scan is announced again.
    public static func scanAnnouncement(
        previous: SafetyNumberComparison?,
        current: SafetyNumberComparison?
    ) -> String? {
        guard let current, current != previous else { return nil }
        return current == .match ? matchText : mismatchText
    }

    /// VoiceOver reads the groups one by one, digit by digit ("3 0 0 3 5, 4 4 7 …").
    public static func accessibilityLabel(_ groups: [String]) -> String {
        groups.map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", ")
    }
}
