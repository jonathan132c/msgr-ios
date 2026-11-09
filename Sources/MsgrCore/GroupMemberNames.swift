import Foundation

/// Shared first-name formatting for group system rows and Add members' done text, keeping member order and using
/// "Unknown" for missing or blank names without introducing dependencies between their presenter modules.
public enum GroupMemberNames {
    /// The first space-separated word after trimming surrounding whitespace and newlines, or "Unknown" when blank.
    public static func firstName(_ name: String?) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: " ").first.map(String.init) ?? "Unknown"
    }

    /// Joins already prepared strings as "A", "A and B" or "A, B and C", without normalizing them; empty in, empty out.
    public static func joined(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Extracts first names and joins them in input order, retaining an "Unknown" for each unnamed member.
    public static func joinedFirstNames(_ names: [String?]) -> String {
        joined(names.map(firstName))
    }
}
