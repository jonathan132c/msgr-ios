import MsgrAPI
import MsgrCore

/// The signed tier activation boundary. It returns the granted tier without committing intent or provider state.
public struct BackupTierActivator: Sendable {
    private let client: MsgrClient
    private let now: BackupRequestSigner.Clock

    public init(client: MsgrClient, now: @escaping BackupRequestSigner.Clock = BackupRequestSigner.systemClock) {
        self.client = client
        self.now = now
    }

    /// No billing UI or receipt fabrication: the existing server provider decides whether to grant this request.
    public func activate(_ tier: BackupTier, keys: BackupKeys) async throws(BackupEnrollmentFailure) -> BackupTier {
        do {
            let granted = try await client.setBackupTier(
                tier == .paid ? .paid : .free, signer: BackupRequestSigner(keys: keys, now: now)
            )
            return granted == .paid ? .paid : .free
        } catch {
            throw .network
        }
    }
}
