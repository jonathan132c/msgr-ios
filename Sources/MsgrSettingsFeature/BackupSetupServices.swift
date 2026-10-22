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
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .grayscale
            info.jobName = "msgr recovery key"
            let controller = UIPrintInteractionController.shared
            controller.printInfo = info
            controller.printFormatter = UISimpleTextPrintFormatter(text: text)
            controller.present(animated: true)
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
            let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            // Copy is available through the expiring, local-only action on the recovery-key screen.
            // The system activity would bypass those pasteboard options.
            controller.excludedActivityTypes = [.copyToPasteboard]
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
