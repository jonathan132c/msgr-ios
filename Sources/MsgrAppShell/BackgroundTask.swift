#if canImport(UIKit)
    import UIKit

    /// One UIKit identifier, ended exactly once by the shared lifecycle owner after storage is safe to suspend.
    @MainActor
    final class BackgroundTask {
        private let application: UIApplication
        private var identifier: UIBackgroundTaskIdentifier = .invalid

        private init(application: UIApplication) {
            self.application = application
        }

        static func begin(
            name: String,
            onExpiry: @escaping @MainActor () -> Void
        ) -> BackgroundDatabaseLifecycle.EndTask? {
            let task = BackgroundTask(application: .shared)
            task.identifier = task.application.beginBackgroundTask(withName: name) {
                MainActor.assumeIsolated { onExpiry() }
            }
            guard task.identifier != .invalid else { return nil }
            return { task.end() }
        }

        private func end() {
            guard identifier != .invalid else { return }
            let ended = identifier
            identifier = .invalid
            application.endBackgroundTask(ended)
        }
    }
#endif
