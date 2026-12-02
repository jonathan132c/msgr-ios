#if os(iOS)
    import SwiftUI
    import UIKit

    /// Presents the system share sheet for a URL from an app-owned button.
    public struct MsgrURLShareSheet: UIViewControllerRepresentable, Identifiable {
        private let url: URL

        public nonisolated var id: URL {
            url
        }

        public init(url: URL) {
            self.url = url
        }

        public func makeUIViewController(context _: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [url], applicationActivities: nil)
        }

        public func updateUIViewController(_: UIActivityViewController, context _: Context) {}
    }
#endif
