import MsgrAPI

/// The live `DiscoverabilitySetting` (MSGR-2.9-IOS): `MsgrClient.setDiscoverability(byNumber:)` for this device's
/// credential. The body is exactly `{"byNumber": <bool>}`.
public struct ClientDiscoverability: DiscoverabilitySetting {
    private let client: MsgrClient

    public init(client: MsgrClient) {
        self.client = client
    }

    public func set(byNumber: Bool) async throws {
        try await client.setDiscoverability(byNumber: byNumber)
    }
}
