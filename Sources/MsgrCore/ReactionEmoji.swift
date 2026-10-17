/// A reaction is one emoji grapheme, limited to 64 UTF-8 bytes to bound hostile input.
public enum ReactionEmoji {
    public static let maximumUTF8Bytes = 64

    public static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.prefix(maximumUTF8Bytes + 1).count <= maximumUTF8Bytes,
              value.count == 1 else { return false }
        let scalars = Array(value.unicodeScalars)
        if scalars.last?.value == 0x20E3 {
            return (scalars.count == 2 || (scalars.count == 3 && scalars[1].value == 0xFE0F))
                && isKeycapBase(scalars[0])
        }
        if scalars.count == 2, isRegionalIndicator(scalars[0]), isRegionalIndicator(scalars[1]) {
            return true
        }
        return isEmojiSequence(scalars)
    }

    private static func isEmojiSequence(_ scalars: [Unicode.Scalar]) -> Bool {
        var index = 0
        while index < scalars.count {
            let base = scalars[index]
            guard base.properties.isEmoji, !base.properties.isEmojiModifier,
                  !isRegionalIndicator(base), !isKeycapBase(base) else { return false }
            index += 1
            var selected = false
            if index < scalars.count, scalars[index].value == 0xFE0F {
                selected = true
                index += 1
            }
            var modified = false
            if index < scalars.count, scalars[index].properties.isEmojiModifier {
                guard base.properties.isEmojiModifierBase else { return false }
                modified = true
                index += 1
            }
            guard base.properties.isEmojiPresentation || selected || modified else { return false }
            if index == scalars.count {
                return true
            }
            guard scalars[index].value == 0x200D else { return false }
            index += 1
            guard index < scalars.count else { return false }
        }
        return false
    }

    private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6 ... 0x1F1FF).contains(scalar.value)
    }

    private static func isKeycapBase(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x23 || scalar.value == 0x2A || (0x30 ... 0x39).contains(scalar.value)
    }
}
