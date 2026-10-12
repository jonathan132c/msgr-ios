import MsgrAPI
import MsgrCore

/// The live `RegistrationLockSetting`: `MsgrClient.setRegistrationLock(pin:)` / `clearRegistrationLock()` for this
/// device's credential. The PIN passes straight into the request body; nothing here keeps or logs it.
public struct ClientRegistrationLock: RegistrationLockSetting {
    private let client: MsgrClient

    public init(client: MsgrClient) {
        self.client = client
    }

    public func set(pin: RegistrationLockPin) async throws {
        try await client.setRegistrationLock(pin: pin)
    }

    public func clear() async throws {
        try await client.clearRegistrationLock()
    }
}
