#if os(iOS)
    import Foundation

    /// The live attachment transport on iOS (MSGR-5.5-IOS): one background `URLSession`
    /// (`com.jonathanecole.msgr.attachments`), so an upload or download the user started keeps going when the app is
    /// backgrounded. Background sessions take no completion handlers, so the delegate bridges each task's completion to
    /// the continuation registered under its `taskIdentifier`.
    ///
    /// Invariants (with `AttachmentObjectTransport`'s): uploads are `uploadTask(with:fromFile:)` of an already sealed
    /// file; a finished download is moved into a caller-owned temporary file INSIDE the delegate callback (the system
    /// deletes its own location when the callback returns); `handleEvents` keeps the app delegate's completion handler
    /// until the session reports its events delivered. If the process was relaunched for the session, no continuation
    /// waits on a task: an upload's message stays pending and an incoming attachment's row stays `pending`, retried by
    /// the next download pass. Nothing here logs.
    ///
    /// `@unchecked Sendable` because the lock guards every mutable slot, the same precedent as `InMemoryKeychain`.
    public final class BackgroundAttachmentTransport: NSObject, AttachmentObjectTransport, @unchecked Sendable {
        /// The background session's identifier, which `handleEventsForBackgroundURLSession` is called with.
        public static let identifier = "com.jonathanecole.msgr.attachments"
        /// The process's one background transport (a background identifier may back only one session).
        public static let shared = BackgroundAttachmentTransport()

        private let lock = NSLock()
        private var session: URLSession?
        private var waiting: [Int: CheckedContinuation<Result<URL?, MsgrAPIError>, Never>] = [:]
        private var downloaded: [Int: URL] = [:]
        private var bodies: [Int: Data] = [:]
        private var eventsDelivered: (@Sendable () -> Void)?

        /// The longest one transfer may take, waiting for connectivity included. A background task otherwise keeps the
        /// 7-day default and waits for a network, so `run` would stay suspended: the sequential download pass (and
        /// every later one behind it) would stall, and a voice send would stay `.sending`. When it fires the task
        /// completes with `URLError.timedOut`, a `.transport` failure: a download stays `pending` for the next pass.
        /// 15 minutes outlasts the presigned GET's 10-minute validity (a request must START within it) and stays inside
        /// the PUT's 1 hour.
        public static let resourceTimeout: TimeInterval = 15 * 60
        /// The longest a transfer may sit without receiving data.
        public static let requestTimeout: TimeInterval = 60

        override private init() {
            super.init()
            let configuration = Self.makeConfiguration()
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            lock.withLock { self.session = session }
        }

        /// The background session's configuration: relaunches the app for its events, never discretionary, no cache,
        /// and bounded by `resourceTimeout` / `requestTimeout`. Public so the app-hosted tests can assert it
        /// (building a configuration opens no session).
        public static func makeConfiguration() -> URLSessionConfiguration {
            let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
            configuration.urlCache = nil
            configuration.timeoutIntervalForResource = resourceTimeout
            configuration.timeoutIntervalForRequest = requestTimeout
            return configuration
        }

        public func put(fileAt file: URL, to url: URL, headers: [String: String]) async throws(MsgrAPIError) {
            let request = URLSessionAttachmentTransport.putRequest(url: url, headers: headers)
            guard let session = lock.withLock({ session }) else { throw .transport(URLError(.cancelled)) }
            let task = session.uploadTask(with: request, fromFile: file)
            _ = try await run(task).get()
        }

        public func get(from url: URL) async throws(MsgrAPIError) -> URL {
            try await get(from: url, headers: [:])
        }

        public func get(from url: URL, headers: [String: String]) async throws(MsgrAPIError) -> URL {
            guard let session = lock.withLock({ session }) else { throw .transport(URLError(.cancelled)) }
            let request = URLSessionAttachmentTransport.getRequest(url: url, headers: headers)
            let task = session.downloadTask(with: request)
            guard let file = try await run(task).get() else { throw .transport(URLError(.cannotOpenFile)) }
            return file
        }

        /// The app delegate's `handleEventsForBackgroundURLSession`: keeps `completion` for this session's identifier
        /// (returns false for any other) and calls it once the session has delivered its events.
        @discardableResult
        public func handleEvents(identifier: String, completion: @escaping @Sendable () -> Void) -> Bool {
            guard identifier == Self.identifier else { return false }
            lock.withLock { eventsDelivered = completion }
            return true
        }

        /// A cancelled caller (Turn off stopping a backup run, MSGR-9.7-IOS) cancels the URLSession task, which then
        /// completes through the delegate as a `.transport` failure instead of being waited out.
        private func run(_ task: URLSessionTask) async -> Result<URL?, MsgrAPIError> {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    lock.withLock { waiting[task.taskIdentifier] = continuation }
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        }

        fileprivate func received(_ data: Data, task: Int) {
            lock.withLock { bodies[task, default: Data()].append(data) }
        }

        fileprivate func finishedDownload(at location: URL, task: Int) {
            // Must move before returning: the system deletes `location` when this callback ends.
            guard let claimed = try? URLSessionAttachmentTransport.claim(location) else { return }
            lock.withLock { downloaded[task] = claimed }
        }

        fileprivate func completed(_ task: URLSessionTask, error: (any Error)?) {
            let id = task.taskIdentifier
            let (continuation, file, body) = lock.withLock {
                (waiting.removeValue(forKey: id), downloaded.removeValue(forKey: id), bodies.removeValue(forKey: id))
            }
            let result: Result<URL?, MsgrAPIError>
            if let error {
                result = .failure(.transport(error as? URLError ?? URLError(.unknown)))
            } else if let response = task.response {
                do throws(MsgrAPIError) {
                    try URLSessionAttachmentTransport.check(response, body: body ?? Data())
                    result = .success(file)
                } catch {
                    result = .failure(error)
                }
            } else {
                result = .failure(.transport(URLError(.badServerResponse)))
            }
            if case .failure = result, let file {
                try? FileManager.default.removeItem(at: file)
            }
            guard let continuation else {
                // Relaunched for this session: nobody awaits the task, so drop what it produced.
                if let file {
                    try? FileManager.default.removeItem(at: file)
                }
                return
            }
            continuation.resume(returning: result)
        }

        fileprivate func eventsFinished() {
            let completion = lock.withLock {
                defer { eventsDelivered = nil }
                return eventsDelivered
            }
            guard let completion else { return }
            DispatchQueue.main.async { completion() }
        }
    }

    extension BackgroundAttachmentTransport: URLSessionDataDelegate, URLSessionDownloadDelegate {
        public func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            received(data, task: dataTask.taskIdentifier)
        }

        public func urlSession(
            _: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            finishedDownload(at: location, task: downloadTask.taskIdentifier)
        }

        public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            completed(task, error: error)
        }

        public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            eventsFinished()
        }
    }
#endif
