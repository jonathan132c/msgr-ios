import Foundation
import OSLog

/// Captures everything this test process logs while it is running (MSGR-8.8-IOS AC3, MSGR-7.4-IOS's linked-state
/// flow): its stdout and stderr (where `print`, `debugPrint`, `dump` and `NSLog` write) redirected into temporary
/// files, and its unified-log entries (`os_log`, `Logger`, `NSLog`) read back from
/// `OSLogStore(scope: .currentProcessIdentifier)`.
///
/// MsgrAppShellTests and MsgrProtocolTests each keep a byte-identical copy (like TestClock): a SwiftPM test target
/// cannot depend on another,
/// a shared helper library target outside Sources/ is refused by the CI coverage gate (scripts/ci/coverage.py:
/// "Production target outside covered roots"), and a symlink makes both targets report the same resolved file
/// ("Duplicate coverage filename"). Keep the two copies identical: a fix to the canary or the redirects goes into
/// both; ProcessLogCaptureCopyTests fails when they differ.
///
/// A capture proves it can see before it is believed: `finish()` emits a unique canary through every channel and
/// waits (bounded) until the canary is read back from each one, so an empty capture can never pass as "nothing
/// logged". Entries are kept only from the capture's start up to the canary.
final class ProcessLogCapture {
    /// What was captured, per channel.
    struct Captured {
        let standardOutput: String
        let standardError: String
        let unifiedLog: [String]

        var all: String {
            ([standardOutput, standardError] + unifiedLog).joined(separator: "\n")
        }
    }

    private struct Redirect {
        let fd: Int32
        let saved: Int32
        let file: URL
    }

    private let started: Date
    private let directory: URL
    private var redirects: [Redirect] = []

    /// Starts redirecting stdout and stderr; the unified log is read from `started` on.
    init() throws {
        started = Date().addingTimeInterval(-1)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("LogCapture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fflush(nil)
        for (fd, name) in [(STDOUT_FILENO, "stdout"), (STDERR_FILENO, "stderr")] {
            let file = directory.appendingPathComponent(name)
            let target = open(file.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard target >= 0 else {
                restore()
                throw CaptureError.cannotRedirect(name)
            }
            let saved = dup(fd)
            guard saved >= 0, dup2(target, fd) >= 0 else {
                close(target)
                restore()
                throw CaptureError.cannotRedirect(name)
            }
            close(target)
            redirects.append(Redirect(fd: fd, saved: saved, file: file))
        }
    }

    deinit {
        restore()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Why a capture could not be trusted.
    enum CaptureError: Error {
        case cannotRedirect(String)
        case canaryNeverSeen(String)
    }

    /// Emits the canary through stdout, stderr and the unified log, restores stdout / stderr, and returns what was
    /// captured once the canary is visible on every channel (bounded at 10 s; throws naming the blind channel).
    func finish() async throws -> Captured {
        let canary = "msgr-log-capture-canary-\(UUID().uuidString)"
        print(canary)
        FileHandle.standardError.write(Data("\(canary)\n".utf8))
        Logger(subsystem: "com.jonathanecole.msgr.tests", category: "log-capture")
            .notice("\(canary, privacy: .public)")
        fflush(nil)
        let files = redirects.map(\.file)
        restore()
        let output = (try? String(contentsOf: files[0], encoding: .utf8)) ?? ""
        let error = (try? String(contentsOf: files[1], encoding: .utf8)) ?? ""
        guard output.contains(canary) else { throw CaptureError.canaryNeverSeen("stdout") }
        guard error.contains(canary) else { throw CaptureError.canaryNeverSeen("stderr") }

        let deadline = Date().addingTimeInterval(10)
        while true {
            let entries = try unifiedLog()
            if let end = entries.firstIndex(where: { $0.contains(canary) }) {
                return Captured(standardOutput: output, standardError: error, unifiedLog: Array(entries[..<end]))
            }
            guard Date() < deadline else { throw CaptureError.canaryNeverSeen("unified log") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Every unified-log message of this process since the capture started, oldest first.
    private func unifiedLog() throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: started))
        return entries.compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
    }

    private func restore() {
        fflush(nil)
        for redirect in redirects {
            dup2(redirect.saved, redirect.fd)
            close(redirect.saved)
        }
        redirects = []
    }
}
