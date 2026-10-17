import Foundation
#if canImport(UIKit)
    import UIKit
    import UniformTypeIdentifiers
#endif

/// Copy (MSGR-5.7-IOS): puts a message's text on the pasteboard for this device only (`localOnly`, never Universal
/// Clipboard) and expiring after `lifetime`, like the Username screen's Copy. A no-op where UIKit does not exist.
enum MessagePasteboard {
    static let lifetime: TimeInterval = 60

    static func copy(_ text: String) {
        #if canImport(UIKit)
            UIPasteboard.general.setItems(
                [[UTType.utf8PlainText.identifier: text]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)]
            )
        #endif
    }
}
