/// MSGR-33.17-IOS: the system-row copy of a screenshot-requirement change (docs/content-schema.md "Screenshot policy").
///
/// One owner of the six strings, so the storage writers, the group writers and their tests can never drift. The
/// `remoteChange` name is the conversation's title (or "Unknown") and is never an aci or a number.
public enum ScreenshotRequirementText {
    /// This account turned the requirement on or off (a local toggle, another own device's sync, a group admin's PATCH
    /// made here): "You required screenshot blocking" / "You stopped requiring screenshot blocking".
    public static func localChange(required: Bool) -> String {
        required ? "You required screenshot blocking" : "You stopped requiring screenshot blocking"
    }

    /// The peer `name` turned the requirement on or off: "<Name> requires screenshot blocking" /
    /// "<Name> stopped requiring screenshot blocking".
    public static func remoteChange(name: String, required: Bool) -> String {
        required ? "\(name) requires screenshot blocking" : "\(name) stopped requiring screenshot blocking"
    }

    /// A group's fetched `blockScreenshotters` changed: "Screenshot blocking is now required in this group" /
    /// "Screenshot blocking is no longer required in this group".
    public static func groupChange(required: Bool) -> String {
        required
            ? "Screenshot blocking is now required in this group"
            : "Screenshot blocking is no longer required in this group"
    }
}
