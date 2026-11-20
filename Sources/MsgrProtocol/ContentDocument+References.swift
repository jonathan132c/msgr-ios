/// The unchanged quote/target values, kept apart from the wire codec for its file length limit (MSGR-23.3-IOS).
public extension ContentDocument {
    /// The quoted message a text refers to.
    struct Quote: Codable, Equatable, Sendable {
        public let timestamp: Int64
        public let authorAci: String
        public let text: String

        public init(timestamp: Int64, authorAci: String, text: String) {
            self.timestamp = timestamp
            self.authorAci = authorAci
            self.text = text
        }
    }

    /// The message a reaction or pin refers to: its content timestamp and its author's aci (lowercase UUID).
    struct Target: Equatable, Sendable {
        public let timestamp: Int64
        public let authorAci: String

        public init(timestamp: Int64, authorAci: String) {
            self.timestamp = timestamp
            self.authorAci = authorAci
        }
    }
}
