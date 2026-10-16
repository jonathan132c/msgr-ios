import CryptoKit
import Foundation
import MsgrCore

/// Why a discovery run stopped. Payload-free except `request`, which carries only a status and a server body.
public enum DiscoveryFailure: Error, Equatable, Sendable {
    /// The server's pepper is not base64 (or is empty); nothing was uploaded.
    case malformedPepper
    /// The server refused for longer than a run waits (the per-day hash budget: `retryAfter` seconds, to the next
    /// 00:00 UTC), or kept refusing after `DiscoveryManager.maxRateLimitRetries` waits. The run returns no matches.
    case rateLimited(retryAfter: Int64?)
    /// Anything else (offline, 401, 5xx, a missing credential).
    case request(MsgrAPIError)
}

/// One matched address-book number: the number (in memory only, so the caller can label it), the hash the server
/// matched, and the account's aci.
public struct DiscoveryMatch: Equatable, Hashable, Sendable {
    public let number: E164
    public let numberHash: String
    public let aci: String

    public init(number: E164, numberHash: String, aci: String) {
        self.number = number
        self.numberHash = numberHash
        self.aci = aci
    }
}

/// Contact discovery over MSGR-2.3-SERVER's routes (MSGR-2.9-IOS): `GET /discovery/pepper`, then
/// `POST /discovery/numbers` in batches.
///
/// Invariants:
/// - Only hashes leave the device: each number is hashed locally as standard base64 of HMAC-SHA256(key: the pepper's
///   bytes, message: the E.164 string's UTF-8) — the server's own `number_hash` (`docs/discovery.md`). CryptoKit's HMAC
///   here is a lookup digest, like the username lookup's SHA-256, never message cryptography. No raw number and no
///   contact name is ever in a request; a `DiscoveryMatch` keeps the number in memory for the caller only.
/// - Numbers are de-duplicated before hashing and sent in batches of at most `batchSize` (1,000, the server's cap), so
///   2,500 unique numbers are exactly three requests (1,000 / 1,000 / 500). A run sends at most `dailyHashBudget`
///   (20,000) hashes; the rest are not looked up (`DiscoveryOutcome.skipped`).
/// - Pacing is proactive: the server allows `requestsPerWindow` (2) lookups per sliding `window` (60 s) per account, so
///   before a third request inside a window the manager waits (injected `sleep`, measured on the injected `now`) until
///   the oldest leaves it — it never spends a request on a predictable 429. A 429 that still arrives is waited out
///   (its `retryAfter`, else one window) and the same batch retried, at most `maxRateLimitRetries` times; a refusal
///   longer than `maxWait` (the daily budget) stops the run with `.rateLimited`.
/// - An actor, so pacing holds across runs. Nothing here logs (SwiftLint no_logging_in_api).
public actor DiscoveryManager {
    public typealias Sleeper = @Sendable (Duration) async throws -> Void

    public static let batchSize = 1000
    public static let dailyHashBudget = 20000
    public static let requestsPerWindow = 2
    public static let window: TimeInterval = 60
    /// Slack added to a computed wait so the server's window has certainly moved on.
    public static let pacingSlack: TimeInterval = 1
    public static let maxRateLimitRetries = 2
    /// The longest refusal a run waits out instead of stopping.
    public static let maxWait: TimeInterval = 120

    private let client: MsgrClient
    private let now: @Sendable () -> Date
    private let sleep: Sleeper
    private var recentRequests: [Date] = []

    public init(
        client: MsgrClient,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }
    ) {
        self.client = client
        self.now = now
        self.sleep = sleep
    }

    /// Looks `numbers` up: their matches, and how many unique numbers were left out by the daily budget.
    public func discover(_ numbers: [E164]) async throws(DiscoveryFailure) -> DiscoveryOutcome {
        var seen = Set<E164>()
        let unique = numbers.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return DiscoveryOutcome(matches: [], skipped: 0) }
        let pepper: Data
        do {
            let response = try await client.discoveryPepper()
            guard let bytes = Data(base64Encoded: response.pepper), !bytes.isEmpty else {
                throw DiscoveryFailure.malformedPepper
            }
            pepper = bytes
        } catch let failure as DiscoveryFailure {
            throw failure
        } catch let error as MsgrAPIError {
            throw .request(error)
        } catch {
            throw .request(.transport(URLError(.unknown)))
        }
        let looked = Array(unique.prefix(Self.dailyHashBudget))
        let key = SymmetricKey(data: pepper)
        var byHash: [String: E164] = [:]
        var hashes: [String] = []
        for number in looked {
            let hash = Self.numberHash(number, key: key)
            if byHash.updateValue(number, forKey: hash) == nil {
                hashes.append(hash)
            }
        }
        var matches: [DiscoveryMatch] = []
        var start = 0
        while start < hashes.count {
            let batch = Array(hashes[start ..< min(start + Self.batchSize, hashes.count)])
            let sent = Set(batch)
            for match in try await lookUp(batch) {
                // Only a hash this batch asked about counts, and each once: a server answer can add nothing else.
                guard sent.contains(match.numberHash), let number = byHash.removeValue(forKey: match.numberHash)
                else { continue }
                matches.append(DiscoveryMatch(
                    number: number,
                    numberHash: match.numberHash,
                    aci: match.aci.lowercased()
                ))
            }
            start += Self.batchSize
        }
        return DiscoveryOutcome(matches: matches, skipped: unique.count - looked.count)
    }

    /// Standard base64 of HMAC-SHA256(key: `pepper`, message: `number.value` UTF-8): the server's `number_hash`.
    public static func numberHash(_ number: E164, pepper: Data) -> String {
        numberHash(number, key: SymmetricKey(data: pepper))
    }

    private static func numberHash(_ number: E164, key: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(number.value.utf8), using: key)).base64EncodedString()
    }

    /// One batch, paced and retried on 429.
    private func lookUp(_ batch: [String]) async throws(DiscoveryFailure) -> [DiscoveryNumbersResponse.Match] {
        var refusals = 0
        while true {
            try await waitForWindow()
            recentRequests.append(now())
            do {
                return try await client.discoverNumbers(hashes: batch).matches
            } catch let .rateLimited(retryAfter) {
                refusals += 1
                let wait = retryAfter.map(TimeInterval.init) ?? Self.window
                guard refusals <= Self.maxRateLimitRetries, wait <= Self.maxWait else {
                    throw .rateLimited(retryAfter: retryAfter)
                }
                try await pause(wait)
            } catch {
                throw .request(error)
            }
        }
    }

    /// Waits until another request fits the sliding window.
    private func waitForWindow() async throws(DiscoveryFailure) {
        let current = now()
        recentRequests.removeAll { current.timeIntervalSince($0) >= Self.window }
        guard recentRequests.count >= Self.requestsPerWindow, let oldest = recentRequests.first else { return }
        let wait = Self.window - current.timeIntervalSince(oldest) + Self.pacingSlack
        try await pause(wait)
        let after = now()
        recentRequests.removeAll { after.timeIntervalSince($0) >= Self.window }
    }

    private func pause(_ seconds: TimeInterval) async throws(DiscoveryFailure) {
        do {
            try await sleep(.milliseconds(Int64((max(0, seconds) * 1000).rounded(.up))))
        } catch {
            throw .request(.transport(URLError(.cancelled)))
        }
    }
}

/// What one discovery run found.
public struct DiscoveryOutcome: Equatable, Sendable {
    public let matches: [DiscoveryMatch]
    /// Unique numbers not looked up because the run hit `DiscoveryManager.dailyHashBudget`.
    public let skipped: Int

    public init(matches: [DiscoveryMatch], skipped: Int) {
        self.matches = matches
        self.skipped = skipped
    }
}
