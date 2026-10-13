import Foundation
import MsgrCore
#if canImport(UIKit)
    import UIKit
    import UniformTypeIdentifiers
#endif
#if os(iOS)
    import SwiftUI
#endif

/// Where the confirmed username is kept on this device (MSGR-4.9-IOS): the app shell fills it with the encrypted
/// store's `preferences.username` column (MsgrStorage's `v8_username`); tests use an in-memory fake. This target links
/// no MsgrStorage, so persistence is reached only through this seam.
public protocol UsernameStoring: Sendable {
    /// The stored username, or nil when the account has none.
    func loadUsername() throws -> Username?
    /// Replaces the stored username; nil clears it.
    func saveUsername(_ username: Username?) throws
}

/// Where Copy puts the share link. The live one is `SystemUsernamePasteboard`; tests record the call.
public protocol UsernamePasteboard: Sendable {
    /// Puts `link` on the pasteboard so it expires `expiresAfter` seconds from now and, when `localOnly`, never syncs
    /// to the user's other devices through Universal Clipboard.
    func copy(_ link: String, expiresAfter: TimeInterval, localOnly: Bool)
}

#if canImport(UIKit)
    /// `UIPasteboard.general` with an expiration date and the local-only option: the link leaves the pasteboard on its
    /// own and never reaches another device's clipboard.
    public struct SystemUsernamePasteboard: UsernamePasteboard {
        public init() {}

        public func copy(_ link: String, expiresAfter: TimeInterval, localOnly: Bool) {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: link]],
                options: [
                    .expirationDate: Date().addingTimeInterval(expiresAfter),
                    .localOnly: localOnly,
                ]
            )
        }
    }
#endif

#if os(iOS)
    /// The system share sheet (`UIActivityViewController`) for one URL: Share link's destination.
    struct ActivityShareSheet: UIViewControllerRepresentable {
        let url: URL

        func makeUIViewController(context _: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [url], applicationActivities: nil)
        }

        func updateUIViewController(_: UIActivityViewController, context _: Context) {}
    }
#endif
