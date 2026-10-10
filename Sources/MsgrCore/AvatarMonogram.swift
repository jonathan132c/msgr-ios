/// The initials-avatar rules every screen shares (the chat list's rows and the conversation header), so the same
/// conversation always draws the same two letters on the same tint, with no edge between feature modules.
public enum AvatarMonogram {
    /// The first letters of the first two words, or the first two letters of a single word, uppercased.
    public static func initials(for name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = if words.count >= 2 {
            String(words[0].prefix(1)) + String(words[1].prefix(1))
        } else {
            String(words.first?.prefix(2) ?? "")
        }
        return letters.uppercased()
    }

    /// A stable index in `0 ..< count`: 64-bit FNV-1a over the id's UTF-8 bytes (never `hashValue`, which is seeded
    /// per process), so a conversation keeps its tint across launches.
    public static func tintIndex(for id: String, count: Int) -> Int {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(max(count, 1)))
    }
}
