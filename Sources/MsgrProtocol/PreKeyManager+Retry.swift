import MsgrAPI

extension PreKeyManager {
    /// Why `withRetry` stopped without a result.
    enum Attempt: Error {
        /// 409 `PREKEY_POOL_FULL`.
        case poolFull
        case failed(PreKeyFailure)

        /// `poolFull` outside the initial upload means the count this run just read was wrong: not retryable.
        var failure: PreKeyFailure {
            switch self {
            case .poolFull: .rejected(status: 409)
            case let .failed(failure): failure
            }
        }
    }

    enum Classification: Equatable {
        case retry(retryAfterSeconds: Int64?)
        case poolFull
        case stop(PreKeyFailure)
    }

    /// Runs `operation` until it succeeds, sleeping `UploadBackoff.delay(afterFailures:)` after each retryable
    /// failure (a 429's own delay, up to the cap, when longer). The sleeper throwing — the task was cancelled — ends
    /// it with `.cancelled`.
    func withRetry<T>(_ operation: () async throws(MsgrAPIError) -> T) async throws(Attempt) -> T {
        var failures = 0
        while true {
            if Task.isCancelled {
                throw .failed(.cancelled)
            }
            do throws(MsgrAPIError) {
                return try await operation()
            } catch {
                let retryAfterSeconds: Int64?
                switch Self.classify(error) {
                case .poolFull: throw .poolFull
                case let .stop(failure): throw .failed(failure)
                case let .retry(seconds): retryAfterSeconds = seconds
                }
                failures += 1
                var delay = UploadBackoff.delay(afterFailures: failures)
                if let retryAfterSeconds, retryAfterSeconds > 0 {
                    delay = max(delay, min(.seconds(retryAfterSeconds), UploadBackoff.cap))
                }
                do {
                    try await sleep(delay)
                } catch {
                    throw .failed(.cancelled)
                }
            }
        }
    }

    /// Retryable: no connection, 5xx, 408, 429. Fatal: 409 `IDENTITY_KEY_MISMATCH`; 401 is `.notRegistered`. Anything
    /// else is a refusal no retry fixes.
    static func classify(_ error: MsgrAPIError) -> Classification {
        switch error {
        case .transport:
            .retry(retryAfterSeconds: nil)
        case let .rateLimited(retryAfter):
            .retry(retryAfterSeconds: retryAfter)
        case .unauthorized, .missingCredential:
            .stop(.notRegistered)
        case let .http(status, _):
            classifyHTTP(status: status, code: error.serverErrorCode)
        case .locked:
            .stop(.rejected(status: 423))
        case .mismatchedDevices:
            .stop(.rejected(status: 409))
        case .staleDevices:
            .stop(.rejected(status: 410))
        case .invalidAttachmentID, .insecureObjectURL:
            .stop(.rejected(status: 0))
        case let .undecodableResponse(status):
            .stop(.rejected(status: status))
        }
    }

    private static func classifyHTTP(status: Int, code: String?) -> Classification {
        if status == 409 {
            switch code {
            case "IDENTITY_KEY_MISMATCH": return .stop(.identityMismatch)
            case "PREKEY_POOL_FULL": return .poolFull
            default: return .stop(.rejected(status: status))
            }
        }
        if status >= 500 || status == 408 {
            return .retry(retryAfterSeconds: nil)
        }
        return .stop(.rejected(status: status))
    }
}
