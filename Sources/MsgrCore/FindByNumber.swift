/// Who can find this account by its phone number through contact discovery (MSGR-2.9-IOS, the Privacy screen's "Who
/// can find me by number"). It is sent to the server as `PUT /accounts/discoverability {byNumber}`; the server leaves
/// an account that chose `.nobody` out of every discovery answer (MSGR-2.3-SERVER).
///
/// It is separate from `NumberVisibility` ("Who can see my number"): finding an account by a number someone already has
/// never shows them the number, and a profile never carries it. The raw values are what the v9 `preferences` column
/// stores (its CHECK names exactly these two), so a raw value is never renamed.
public enum FindByNumber: String, CaseIterable, Equatable, Hashable, Sendable {
    case everyone
    case nobody

    /// The value the Privacy row shows.
    public var displayName: String {
        switch self {
        case .everyone: "Everyone"
        case .nobody: "Nobody"
        }
    }

    /// The `byNumber` flag the discoverability request carries.
    public var isDiscoverable: Bool {
        self == .everyone
    }
}
