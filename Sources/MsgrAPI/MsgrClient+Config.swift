import Foundation

/// `GET /config` 200 body (MSGR-31.1-SERVER, msgr-server src/clientconfig/routes.ts): the operator-set client defaults,
/// exactly `{media: {hdDefault}}`. Unknown keys are ignored, so a later server field never breaks the launch read.
public struct ClientConfig: Codable, Equatable, Sendable {
    /// The media defaults.
    public struct Media: Codable, Equatable, Sendable {
        /// Whether the camera's review starts with HD on (MSGR-31.6-IOS).
        public let hdDefault: Bool

        public init(hdDefault: Bool) {
            self.hdDefault = hdDefault
        }
    }

    public let media: Media

    public init(media: Media) {
        self.media = media
    }
}

public extension MsgrClient {
    /// `GET /config` (device auth, MSGR-31.1-SERVER): the client defaults, read once per launch (MSGR-31.6-IOS's HD
    /// default). Throws like every route; the caller keeps its cached value on any failure.
    func clientConfig() async throws(MsgrAPIError) -> ClientConfig {
        try await send(.get, ["config"], auth: .device)
    }
}
