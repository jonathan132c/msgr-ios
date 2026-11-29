/// A reaction is one emoji grapheme, limited to 64 UTF-8 bytes to bound hostile input.
public enum ReactionEmoji {
    public static let maximumUTF8Bytes = 64

    public static func isValid(_ value: String) -> Bool {
        guard value.utf8.prefix(maximumUTF8Bytes + 1).count <= maximumUTF8Bytes,
              let character = value.first, value.count == 1 else { return false }
        return EmojiGrapheme.matchesEmojiSyntax(character)
    }
}

/// Recognizes one emoji as drawn in message text or selected as a reaction.
package enum EmojiGrapheme {
    /// RGI_Emoji_Flag_Sequence from ICU 79.1. Regional indicators also form grapheme pairs for unassigned codes.
    private static let regionFlags = Set("""
    🇦🇨 🇦🇩 🇦🇪 🇦🇫 🇦🇬 🇦🇮 🇦🇱 🇦🇲 🇦🇴 🇦🇶 🇦🇷 🇦🇸 🇦🇹 🇦🇺 🇦🇼 🇦🇽
    🇦🇿 🇧🇦 🇧🇧 🇧🇩 🇧🇪 🇧🇫 🇧🇬 🇧🇭 🇧🇮 🇧🇯 🇧🇱 🇧🇲 🇧🇳 🇧🇴 🇧🇶 🇧🇷
    🇧🇸 🇧🇹 🇧🇻 🇧🇼 🇧🇾 🇧🇿 🇨🇦 🇨🇨 🇨🇩 🇨🇫 🇨🇬 🇨🇭 🇨🇮 🇨🇰 🇨🇱 🇨🇲
    🇨🇳 🇨🇴 🇨🇵 🇨🇶 🇨🇷 🇨🇺 🇨🇻 🇨🇼 🇨🇽 🇨🇾 🇨🇿 🇩🇪 🇩🇬 🇩🇯 🇩🇰 🇩🇲
    🇩🇴 🇩🇿 🇪🇦 🇪🇨 🇪🇪 🇪🇬 🇪🇭 🇪🇷 🇪🇸 🇪🇹 🇪🇺 🇫🇮 🇫🇯 🇫🇰 🇫🇲 🇫🇴
    🇫🇷 🇬🇦 🇬🇧 🇬🇩 🇬🇪 🇬🇫 🇬🇬 🇬🇭 🇬🇮 🇬🇱 🇬🇲 🇬🇳 🇬🇵 🇬🇶 🇬🇷 🇬🇸
    🇬🇹 🇬🇺 🇬🇼 🇬🇾 🇭🇰 🇭🇲 🇭🇳 🇭🇷 🇭🇹 🇭🇺 🇮🇨 🇮🇩 🇮🇪 🇮🇱 🇮🇲 🇮🇳
    🇮🇴 🇮🇶 🇮🇷 🇮🇸 🇮🇹 🇯🇪 🇯🇲 🇯🇴 🇯🇵 🇰🇪 🇰🇬 🇰🇭 🇰🇮 🇰🇲 🇰🇳 🇰🇵
    🇰🇷 🇰🇼 🇰🇾 🇰🇿 🇱🇦 🇱🇧 🇱🇨 🇱🇮 🇱🇰 🇱🇷 🇱🇸 🇱🇹 🇱🇺 🇱🇻 🇱🇾 🇲🇦
    🇲🇨 🇲🇩 🇲🇪 🇲🇫 🇲🇬 🇲🇭 🇲🇰 🇲🇱 🇲🇲 🇲🇳 🇲🇴 🇲🇵 🇲🇶 🇲🇷 🇲🇸 🇲🇹
    🇲🇺 🇲🇻 🇲🇼 🇲🇽 🇲🇾 🇲🇿 🇳🇦 🇳🇨 🇳🇪 🇳🇫 🇳🇬 🇳🇮 🇳🇱 🇳🇴 🇳🇵 🇳🇷
    🇳🇺 🇳🇿 🇴🇲 🇵🇦 🇵🇪 🇵🇫 🇵🇬 🇵🇭 🇵🇰 🇵🇱 🇵🇲 🇵🇳 🇵🇷 🇵🇸 🇵🇹 🇵🇼
    🇵🇾 🇶🇦 🇷🇪 🇷🇴 🇷🇸 🇷🇺 🇷🇼 🇸🇦 🇸🇧 🇸🇨 🇸🇩 🇸🇪 🇸🇬 🇸🇭 🇸🇮 🇸🇯
    🇸🇰 🇸🇱 🇸🇲 🇸🇳 🇸🇴 🇸🇷 🇸🇸 🇸🇹 🇸🇻 🇸🇽 🇸🇾 🇸🇿 🇹🇦 🇹🇨 🇹🇩 🇹🇫
    🇹🇬 🇹🇭 🇹🇯 🇹🇰 🇹🇱 🇹🇲 🇹🇳 🇹🇴 🇹🇷 🇹🇹 🇹🇻 🇹🇼 🇹🇿 🇺🇦 🇺🇬 🇺🇲
    🇺🇳 🇺🇸 🇺🇾 🇺🇿 🇻🇦 🇻🇨 🇻🇪 🇻🇬 🇻🇮 🇻🇳 🇻🇺 🇼🇫 🇼🇸 🇽🇰 🇾🇪 🇾🇹
    🇿🇦 🇿🇲 🇿🇼
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Unicode's subdivision flags for England, Scotland and Wales use tag scalars.
    private static let subdivisionFlags = [
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}",
    ]

    package static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        if let first = scalars.first, isRegionalIndicator(first) {
            return matchesEmojiSyntax(character) && regionFlags.contains(String(character))
        }
        // Only an emoji selector and a skin tone can occur between the first base and its joiner.
        let separator = scalars.dropFirst().prefix(3).first { $0.value != 0xFE0F && !$0.properties.isEmojiModifier }
        if separator?.value == 0x200D {
            return EmojiZWJSequences.supported.contains(String(character))
        }
        let startsWithBlackFlag = scalars.first?.value == 0x1F3F4
        if startsWithBlackFlag, subdivisionFlags.contains(where: { scalars.elementsEqual($0.unicodeScalars) }) {
            return true
        }
        return matchesEmojiSyntax(character)
    }

    fileprivate static func matchesEmojiSyntax(_ character: Character) -> Bool {
        // Message text can contain a single grapheme with arbitrarily many scalars.
        var scalars = character.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }
        if isKeycapBase(first) {
            var next = scalars.next()
            if next?.value == 0xFE0F {
                next = scalars.next()
            }
            return next?.value == 0x20E3 && scalars.next() == nil
        }
        if isRegionalIndicator(first) {
            guard let second = scalars.next(), isRegionalIndicator(second) else { return false }
            return scalars.next() == nil
        }
        return isEmojiSequence(startingWith: first, remaining: &scalars)
    }

    private static func isEmojiSequence(
        startingWith first: Unicode.Scalar,
        remaining scalars: inout Character.UnicodeScalarView.Iterator
    ) -> Bool {
        var base = first
        while true {
            guard base.properties.isEmoji, !base.properties.isEmojiModifier,
                  !isRegionalIndicator(base), !isKeycapBase(base) else { return false }
            var next = scalars.next()
            let selected = next?.value == 0xFE0F
            if selected {
                next = scalars.next()
            }
            let modified = next?.properties.isEmojiModifier == true
            if modified {
                guard base.properties.isEmojiModifierBase else { return false }
                next = scalars.next()
            }
            guard base.properties.isEmojiPresentation || selected || modified else { return false }
            guard let separator = next else { return true }
            guard separator.value == 0x200D, let nextBase = scalars.next() else { return false }
            base = nextBase
        }
    }

    private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6 ... 0x1F1FF).contains(scalar.value)
    }

    private static func isKeycapBase(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x23 || scalar.value == 0x2A || (0x30 ... 0x39).contains(scalar.value)
    }
}
