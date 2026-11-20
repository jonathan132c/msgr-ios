import Foundation
import MsgrCore
#if canImport(UIKit)
    import UIKit
    import UniformTypeIdentifiers
#endif
#if os(iOS)
    import SwiftUI
#endif

/// Why secure-backup setup could not be completed. Payload-free and static: no key, no server answer.
public enum BackupEnrollError: Error, Equatable, Sendable {
    /// The backup could not be registered or its keys stored; nothing was kept and backups stay off.
    case failed
}

/// Turns a confirmed recovery key on as this device's secure backup (MSGR-9.3-IOS). The app shell fills it with
/// MsgrProtocol's `BackupEnroller` (derive the keys, `PUT /backups/auth`, Keychain writes only after a 2xx) and stores
/// the tier intent and the pending state; tests use a recording fake. Data-only: the feature hands over the key it
/// showed and the tier the user picked, and gets back success or a payload-free failure — no derived key ever crosses
/// this seam, and this target does no cryptography.
public protocol BackupEnrolling: Sendable {
    /// Registers the backup and stores its keys, the tier intent and `BackupState.pendingFirstBackup`. Throws when any
    /// part failed, having stored nothing that would report backups as enabled.
    func enroll(_ key: RecoveryKey, tier: BackupTier) async throws(BackupEnrollError)
}

/// Changes an already configured backup's provider without exposing keys or server payloads to Settings.
public protocol BackupTierChanging: Sendable {
    /// Returns only the granted tier. A failed activation leaves the previous confirmed provider in place.
    func changeTier(to tier: BackupTier) async throws(BackupEnrollError) -> BackupTier
}

/// Why Back up now did not complete (MSGR-9.4-IOS). Payload-free and static: no key, no URL, no server answer.
public enum BackupNowError: Error, Equatable, Sendable {
    /// The paid tier is selected but not active yet (MSGR-9.5-IOS installs it): nothing was uploaded instead.
    case paidTierNotActive
    /// The sealed archive is above the free tier's 100 MiB; refused before anything was sent.
    case tooLarge
    /// Secure backups are not (or no longer) set up on this phone.
    case notConfigured
    /// The archive could not be built or uploaded; nothing was recorded.
    case failed
}

/// Runs a secure backup now (MSGR-9.4-IOS). The app shell fills it with MsgrProtocol's `BackupRunner` (archive →
/// gzip → sealed under the Keychain's archive key → signed upload-url → PUT, success recorded only after the upload
/// completed); tests use a scripted fake. Data-only: the feature gets back a time or a payload-free error — no key,
/// archive byte or URL crosses this seam, and the tier is re-derived by the runner, never passed from the screen.
public protocol BackupRunning: Sendable {
    /// When the last backup finished uploading; nil before the first one (or when it cannot be read).
    func lastSuccess() async -> Date?
    /// Runs one backup and returns the success time it recorded.
    func runBackup() async throws(BackupNowError) -> Date
    /// Durable paid media progress, nil for a free or unavailable backup.
    func mediaProgress() async -> BackupMediaProgress?
}

/// Why Turn off did not finish (MSGR-9.7-IOS). Payload-free and static: no key, no server answer.
public enum BackupOffError: Error, Equatable, Sendable {
    /// The stored backup was NOT deleted; backups stay on with their keys.
    case notDeleted
    /// The server deleted the backup, but this phone could not finish clearing its state; Turn off again completes it.
    case cleanupIncomplete
}

/// Turns secure backups off (MSGR-9.7-IOS). The app shell fills it with MsgrProtocol's `BackupDisabler`: cancel and
/// settle any running backup, `DELETE /backups`, and only after the server deleted it store Off and delete the
/// Keychain-held derived keys. Data-only: the feature gets back success or a payload-free error.
public protocol BackupLifecycleManaging: Sendable {
    func turnOff() async throws(BackupOffError)
}

/// Reads the server-verified time of the last stored backup (`GET /backups/info`) for the Privacy row (MSGR-9.7-IOS);
/// nil when there is none or it cannot be read. Data-only.
public protocol BackupInfoReading: Sendable {
    func lastVerifiedBackup() async -> Date?
}

/// Counts of currently eligible paid media, kept separate from complete archive success.
public struct BackupMediaProgress: Equatable, Sendable {
    public let completed: Int
    public let required: Int

    public init(completed: Int, required: Int) {
        self.completed = completed
        self.required = required
    }
}

public extension BackupRunning {
    func mediaProgress() async -> BackupMediaProgress? {
        nil
    }
}

/// Where Copy recovery key puts the key. The live one is `SystemRecoveryKeyPasteboard`; tests record the call.
public protocol RecoveryKeyPasteboard: Sendable {
    /// Puts `text` on the pasteboard so it expires `expiresAfter` seconds from now and, when `localOnly`, never syncs
    /// to the user's other devices through Universal Clipboard.
    func copy(_ text: String, expiresAfter: TimeInterval, localOnly: Bool)
}

/// Where Print or write down sends the key. The live one is `SystemRecoveryKeyPrinter` (`UIPrintInteractionController`
/// on iOS); tests record the call.
public protocol RecoveryKeyPrinting: Sendable {
    /// Opens the system print panel for `text`.
    @MainActor func printPage(_ text: String)
    /// Revoke an unsubmitted print if the setup key is invalidated.
    @MainActor func cancelPrinting()
}

@MainActor
public extension RecoveryKeyPrinting {
    func cancelPrinting() {}
}

#if canImport(UIKit)
    /// `UIPasteboard.general` with an expiration date and the local-only option, as Username's Copy does: the key
    /// leaves the pasteboard on its own and never reaches another device's clipboard.
    public struct SystemRecoveryKeyPasteboard: RecoveryKeyPasteboard {
        public init() {}

        public func copy(_ text: String, expiresAfter: TimeInterval, localOnly: Bool) {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: [
                    .expirationDate: Date().addingTimeInterval(expiresAfter),
                    .localOnly: localOnly,
                ]
            )
        }
    }
#endif

#if os(iOS)
    /// The system print panel (`UIPrintInteractionController`) over a plain-text page holding the key: nothing is
    /// written to a file; the print job is the user's.
    public struct SystemRecoveryKeyPrinter: RecoveryKeyPrinting {
        public init() {}

        @MainActor
        public func printPage(_ text: String) {
            RecoveryKeyPrintSession.shared.open(text)
        }

        @MainActor
        public func cancelPrinting() {
            RecoveryKeyPrintSession.shared.cancel()
        }
    }

    /// Select a printer without rendering a key-bearing system page preview. Pending key material is
    /// revocable until selection; the selected printer receives the explicit print job directly.
    @MainActor
    private final class RecoveryKeyPrintSession {
        static let shared = RecoveryKeyPrintSession()
        private var picker: UIPrinterPickerController?
        private var text: String?
        private var generation: UUID?

        func cancel() {
            text = nil
            generation = nil
            picker?.dismiss(animated: true)
            picker = nil
        }

        func open(_ value: String) {
            cancel()
            let token = UUID()
            generation = token
            text = value
            let chooser = UIPrinterPickerController(initiallySelectedPrinter: nil)
            picker = chooser
            chooser.present(animated: true) { [weak self] chooser, selected, _ in
                guard let self, generation == token else { return }
                let value = text
                text = nil
                generation = nil
                picker = nil
                guard selected, let printer = chooser.selectedPrinter, let value else { return }
                let controller = UIPrintInteractionController.shared
                let info = UIPrintInfo(dictionary: nil)
                info.outputType = .grayscale
                info.jobName = "msgr recovery key"
                controller.printInfo = info
                controller.printFormatter = UISimpleTextPrintFormatter(text: value)
                let submit = controller.print
                if !submit(printer, { controller, _, _ in controller.printFormatter = nil }) {
                    controller.printFormatter = nil
                }
            }
        }
    }

    /// System preview requests receive only an inert label; the key is delivered only after an
    /// explicit destination is selected. The surrounding app sheet remains a sensitive screen.
    final class RecoveryKeyActivityItem: NSObject, UIActivityItemSource {
        private let text: String
        init(_ text: String) {
            self.text = text
        }

        func activityViewControllerPlaceholderItem(_: UIActivityViewController) -> Any {
            "msgr recovery key"
        }

        func activityViewController(
            _: UIActivityViewController,
            itemForActivityType type: UIActivity.ActivityType?
        ) -> Any? {
            type == nil ? nil : text
        }

        func activityViewController(
            _: UIActivityViewController,
            subjectForActivityType _: UIActivity.ActivityType?
        ) -> String {
            "msgr recovery key"
        }
    }

    /// The system share sheet for the recovery key text: Password manager's destination (a password manager's share
    /// extension saves it).
    struct RecoveryKeyShareSheet: UIViewControllerRepresentable {
        let text: String

        func makeUIViewController(context _: Context) -> UIActivityViewController {
            activityController()
        }

        func activityController() -> UIActivityViewController {
            let controller = UIActivityViewController(
                activityItems: [RecoveryKeyActivityItem(text)],
                applicationActivities: nil
            )
            // Copy is available through the expiring, local-only action on the recovery-key screen.
            // The system activity would bypass those pasteboard options.
            controller.excludedActivityTypes = [.copyToPasteboard, .print, .markupAsPDF]
            return controller
        }

        func updateUIViewController(_: UIActivityViewController, context _: Context) {}
    }
#endif

/// A printer that does nothing: macOS builds and previews.
public struct NoRecoveryKeyPrinter: RecoveryKeyPrinting {
    public init() {}

    @MainActor
    public func printPage(_: String) {}
}
