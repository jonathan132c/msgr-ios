#if DEBUG
    import Foundation
    import SwiftUI

    /// DEBUG builds only, and only on the `-msgr-ui-test-chats conversation-attachments` launch: lets a UI test see
    /// whether the seeded view-once photo's encrypted file is still in the throwaway attachment store (MSGR-5.5-IOS
    /// AC5). The UI-test runner is a separate process and cannot read the app's files, so the shell reports it as a
    /// one-point, non-interactive element whose label is `present` or `absent`, re-read four times a second.
    enum UITestAttachmentProbe {
        static let identifier = "ui-test-view-once-file"

        private static let lock = NSLock()
        private nonisolated(unsafe) static var viewOncePhoto: URL?

        /// Records where seeding put the view-once photo's file.
        static func recordViewOncePhoto(_ url: URL?) {
            lock.withLock { viewOncePhoto = url }
        }

        /// The seeded view-once photo's file, when this launch seeded one.
        static var seededViewOncePhoto: URL? {
            lock.withLock { viewOncePhoto }
        }
    }

    /// The probe element itself.
    struct UITestAttachmentProbeView: View {
        let file: URL

        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let present = FileManager.default.fileExists(atPath: file.path)
                Text(present ? "present" : "absent")
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityLabel(present ? "present" : "absent")
                    .accessibilityIdentifier(UITestAttachmentProbe.identifier)
            }
        }
    }
#endif
