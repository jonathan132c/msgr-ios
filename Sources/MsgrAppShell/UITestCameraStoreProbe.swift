#if DEBUG
    import Foundation
    import SwiftUI

    /// DEBUG `-msgr-ui-test-camera` launches only (MSGR-31.16-IOS): an invisible 8 pt element on the camera sheet whose
    /// accessibility value is how many files the camera's `CameraCaptureStore.directory` holds right now, re-read a few
    /// times a second — so a UI test waits for the temporary directory to read "0" after Back (the discard runs off the
    /// main actor), a measured store state, never a fixed sleep. It never lists names or bytes. Never in Release.
    struct UITestCameraStoreProbe: View {
        static let identifier = "ui-test-camera-store"
        /// How often the count is re-read.
        static let interval: TimeInterval = 0.25

        let directory: URL

        /// The number of files in `directory` (none when it does not exist).
        static func fileCount(in directory: URL) -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.count ?? 0
        }

        var body: some View {
            TimelineView(.periodic(from: .now, by: Self.interval)) { _ in
                Color.clear
                    .frame(width: 8, height: 8)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel("Camera store")
                    .accessibilityValue("\(Self.fileCount(in: directory))")
                    .accessibilityIdentifier(Self.identifier)
            }
        }
    }
#endif
