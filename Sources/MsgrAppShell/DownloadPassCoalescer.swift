/// At most ONE attachment download pass at a time for live delivery (MSGR-5.5-IOS). A request while a pass runs is
/// folded into exactly one more pass after it, so a backlog of N attachment messages costs at most two passes, not
/// N + 1 concurrent ones (each a `download-url` request and an object GET per file).
///
/// Main-actor isolated: `request` and the pass loop's bookkeeping run on the main actor, so no lock is needed; the pass
/// itself (`AttachmentDownloader.downloadPending`) runs off it. Nothing here logs.
@MainActor
final class DownloadPassCoalescer {
    private let pass: @Sendable () async -> Void
    private var requestedAgain = false

    /// The loop running passes, or nil when idle; a test awaits it.
    private(set) var running: Task<Void, Never>?

    init(pass: @escaping @Sendable () async -> Void) {
        self.pass = pass
    }

    /// Starts a pass, or, while one runs, asks for one more after it.
    func request() {
        guard running == nil else {
            requestedAgain = true
            return
        }
        running = Task { await self.runPasses() }
    }

    private func runPasses() async {
        repeat {
            requestedAgain = false
            await pass()
        } while requestedAgain
        running = nil
    }
}
