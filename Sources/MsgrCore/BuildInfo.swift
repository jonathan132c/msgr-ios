import Foundation

/// The installed app's marketing version, including the version stamped by release CI.
public enum BuildInfo {
    /// Tools and previews can have their own version; only msgr's application plist identifies this release.
    public static let version = version(in: .main)

    static func version(in bundle: Bundle) -> String {
        guard bundle.bundleIdentifier == "com.jonathanecole.msgr",
              let value = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return "0.1.0" }
        return value
    }
}
