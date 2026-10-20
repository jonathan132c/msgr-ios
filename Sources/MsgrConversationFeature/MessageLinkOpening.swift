import Foundation
import SwiftUI
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// The one way a message link leaves the app (MSGR-5.11-IOS): the conversation's open action (`action`, installed
/// over the message list by `ConversationView`) for a tapped link span, and `open` for a link's accessibility action.
/// Both run only on an explicit user action — never on receive, render, selection or long press — and both re-check
/// the destination at the hand-off itself (`MessageLinks.isAllowed`): anything but an http(s) URL with a host is
/// discarded; an allowed one goes, unchanged, to the system browser.
///
/// It reads nothing from the environment: `action` is one stable value, so installing it never invalidates the views
/// below it.
@MainActor
public enum MessageLinkOpening {
    #if DEBUG
        /// DEBUG builds only: set by the app shell in a UI-test launch, it receives every allowed URL instead of the
        /// system browser, so a UI test can read exactly what a tap handed off. Nil in every other launch.
        public static var uiTestRecorder: (@MainActor (URL) -> Void)?
    #endif

    /// The open action for the message list: a tapped link opens through `handle`.
    static let action = OpenURLAction { url in
        handle(url)
    }

    /// Discards a disallowed `url`; hands an allowed one to the browser.
    static func handle(_ url: URL) -> OpenURLAction.Result {
        guard MessageLinks.isAllowed(url) else { return .discarded }
        #if DEBUG
            if let uiTestRecorder {
                uiTestRecorder(url)
                return .handled
            }
        #endif
        return .systemAction(url)
    }

    /// Opens `url` from a link's accessibility action, through the same checks as a tap.
    static func open(_ url: URL) {
        guard MessageLinks.isAllowed(url) else { return }
        #if DEBUG
            if let uiTestRecorder {
                uiTestRecorder(url)
                return
            }
        #endif
        #if canImport(UIKit)
            UIApplication.shared.open(url)
        #elseif canImport(AppKit)
            NSWorkspace.shared.open(url)
        #endif
    }
}
