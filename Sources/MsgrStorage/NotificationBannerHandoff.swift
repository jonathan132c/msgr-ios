import Foundation

/// MSGR-4.27-IOS: a callback-free expiry handoff beside the notification lock. The app registers its banner BEFORE
/// posting, while holding that lock. Expiry can revoke the post without acquiring the lock or opening the database.
/// The app checks the revocation after its async post returns, withdrawing even a late notification-center result.
/// Only an opaque local message id and registration time are kept. Expiry names the message selected by its run,
/// never whichever banner registered last. A revocation may precede registration and survives it.
/// MSGR-11.177-IOS: these files sit outside the SQLCipher store, so every one (banner, revocation directory, each
/// marker) is device-protected AND excluded from backups, re-applied after each atomic rewrite replaces the file.
public struct NotificationBannerHandoff: Sendable {
    private struct Banner: Codable {
        let messageID: String
        let registeredAt: Date
    }

    private let bannerURL: URL
    private let revocationsURL: URL
    private let now: @Sendable () -> Date

    init(lockURL: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        bannerURL = lockURL.appendingPathExtension("banner")
        revocationsURL = lockURL.appendingPathExtension("revoked")
        self.now = now
    }

    /// A failed handoff write must not discard a silent wake's sole banner. Its notification-lock checks still hold.
    @discardableResult
    public func register(messageID: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: revocationsURL, withIntermediateDirectories: true)
            try Self.protect(revocationsURL)
            // Another message's expiry may already have written its handoff, before that app callback registered.
            // Only the callback that consumed a revocation may remove it; registration never prunes those markers.
            let data = try JSONEncoder().encode(Banner(messageID: messageID, registeredAt: now()))
            try data.write(to: bannerURL, options: .atomic)
            try Self.protect(bannerURL)
            return true
        } catch {
            return false
        }
    }

    /// A hint for a completed app post when the drain found no new or unannounced message. The caller must validate
    /// the row before selecting it. Expiry itself never uses a global registration to choose what to revoke.
    public func registeredMessageID(recentWithin lookback: Duration) -> String? {
        guard let data = try? Data(contentsOf: bannerURL),
              let banner = try? JSONDecoder().decode(Banner.self, from: data),
              (0 ... Double(lookback.components.seconds)).contains(now().timeIntervalSince(banner.registeredAt))
        else { return nil }
        return banner.messageID
    }

    /// MSGR-4.27-IOS: when withdrawing a banner, retire its selection hint while holding notification ownership.
    /// Otherwise the next alert selects the removed banner again and skips older banners still on screen.
    /// Revocations are independent: a late app callback must still observe its own withdrawal decision.
    public func retireRegistration(messageID: String) {
        guard let data = try? Data(contentsOf: bannerURL),
              let banner = try? JSONDecoder().decode(Banner.self, from: data),
              banner.messageID.lowercased() == messageID.lowercased()
        else { return }
        try? FileManager.default.removeItem(at: bannerURL)
    }

    /// Revoke this run's selected message even if the app has not registered it yet. Does not acquire the app lock,
    /// open the database or depend on a notification-center callback. Other messages' posts remain eligible.
    @discardableResult
    public func revoke(messageID: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: revocationsURL, withIntermediateDirectories: true)
            try Self.protect(revocationsURL)
            let url = revocationURL(messageID: messageID)
            try Data().write(to: url, options: .atomic)
            try Self.protect(url)
            return true
        } catch {
            return false
        }
    }

    public func isRevoked(messageID: String) -> Bool {
        FileManager.default.fileExists(atPath: revocationURL(messageID: messageID).path)
    }

    /// Called only after the app has checked the late post and withdrawn it if revoked. Never prune other callbacks'
    /// markers: they may still be suspended before registration or inside the notification center.
    public func finish(messageID: String) {
        try? FileManager.default.removeItem(at: revocationURL(messageID: messageID))
    }

    /// How long a revocation marker may matter. Expiry's late app post resolves within the app process that
    /// registered it, so a marker older than this names a callback that already consumed it or never existed.
    public static let revocationLifetime: Duration = .seconds(600)

    /// Launch sweep: removes revocation markers last written more than `lifetime` ago. Most revoked messages are
    /// never bannered by the app afterwards, so `finish` alone would leave their markers in the shared container.
    /// Recent markers stay: the extension may have revoked a post this process has not registered yet.
    public func pruneRevocations(olderThan lifetime: Duration = revocationLifetime) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(
            at: revocationsURL,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = now().addingTimeInterval(-Double(lifetime.components.seconds))
        for url in names {
            guard let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  written < cutoff
            else { continue }
            try? files.removeItem(at: url)
        }
    }

    /// Device protection plus backup exclusion. An atomic write swaps in a new file, so callers apply this after it.
    private static func protect(_ url: URL) throws {
        try MsgrDatabase.protectFile(at: url)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    private func revocationURL(messageID: String) -> URL {
        // Encoding keeps even a malformed id a single filename, never a path outside the handoff directory.
        // MSGR-11.177-IOS declines a keyed-hash name: both processes would need a shared MAC key readable after
        // first unlock, and the only shared Keychain items are the extension's decryption set (dbKey must not be
        // repurposed as a filename MAC). The ids are random local ids already carried in notification userInfo,
        // and the markers are device-protected and never backed up, so a keyed name adds no confidentiality.
        let name = Data(messageID.lowercased().utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return revocationsURL.appendingPathComponent(name)
    }
}

public extension MessageStore {
    /// The same handoff in the app and extension, independent of their database connections.
    func notificationBannerHandoff() -> NotificationBannerHandoff {
        NotificationBannerHandoff(lockURL: database.notificationLockURL)
    }
}
