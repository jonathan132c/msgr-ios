import Foundation

/// A phone number in E.164 form ("+15550101234"): the number a registration session is opened for.
///
/// Invariants: `value` is "+" followed by digits only; it starts with a calling code from `CallingCode.all`; the
/// national part has a length inside that code's `nationalDigits` range (+1 needs exactly 10) and does not start
/// with 0; the whole number has at most `maxDigits` (15) digits. Input may carry spaces, parentheses, "-" and "."
/// (as typed or as `PhoneNumberFormatter` renders it); anything else is refused. There is no area-code validation:
/// libphonenumber-grade checking is out of scope (no third-party dependencies), so 555 test numbers stay valid.
///
/// A phone number identifies a person, so `description` is redacted: an accidental `print` or interpolation cannot
/// put it in a log line. Read `value` explicitly where the wire needs it.
public struct E164: Equatable, Hashable, Sendable {
    /// E.164's cap on the total digit count (calling code + national number).
    public static let maxDigits = 15

    /// "+" then the digits, e.g. "+15550101234".
    public let value: String
    /// The calling code the number starts with.
    public let callingCode: CallingCode

    /// The national significant number: `value` without "+" and the calling code.
    public var nationalNumber: String {
        String(value.dropFirst(1 + callingCode.dialCode.count))
    }

    /// Returns nil unless the input normalises to a valid number (see the type's invariants).
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "+" else { return nil }
        var digits = ""
        for character in trimmed.dropFirst() {
            if character.isASCII, character.isNumber {
                digits.append(character)
            } else if !Self.separators.contains(character) {
                return nil
            }
        }
        guard digits.count <= Self.maxDigits, let code = CallingCode.longestMatch(digits) else { return nil }
        let national = digits.dropFirst(code.dialCode.count)
        guard code.nationalDigits.contains(national.count), let first = national.first, first != "0" else {
            return nil
        }
        value = "+" + digits
        callingCode = code
    }

    /// Characters a typed or formatted number may carry between digits; they are dropped.
    static let separators: Set<Character> = [" ", "(", ")", "-", "."]
}

extension E164: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "E164(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}

/// One row of the country picker: a calling code, the region it is shown for, and how long a national number
/// under it may be.
///
/// Invariants: `dialCode` is 1–3 ASCII digits not starting with 0; `nationalDigits` is non-empty and every
/// `dialCode.count + nationalDigits.upperBound` stays within `E164.maxDigits`. Several regions can share a dial
/// code (+1 is the US and Canada); parsing picks the first row in `all` for a shared code.
public struct CallingCode: Equatable, Hashable, Sendable, Identifiable {
    /// Digits only, without "+", e.g. "44".
    public let dialCode: String
    /// ISO 3166-1 alpha-2 region, e.g. "GB".
    public let region: String
    /// English display name for the picker.
    public let displayName: String
    /// Allowed lengths of the national significant number.
    public let nationalDigits: ClosedRange<Int>

    public var id: String {
        region
    }

    /// "+" and the dial code, as the field shows it.
    public var prefix: String {
        "+" + dialCode
    }

    public init(dialCode: String, region: String, displayName: String, nationalDigits: ClosedRange<Int>) {
        self.dialCode = dialCode
        self.region = region
        self.displayName = displayName
        self.nationalDigits = nationalDigits
    }

    /// The default selection: +1, United States.
    public static let unitedStates = CallingCode(
        dialCode: "1",
        region: "US",
        displayName: "United States",
        nationalDigits: 10 ... 10
    )

    /// Every code the picker offers, in display order.
    public static let all: [CallingCode] = [
        unitedStates,
        CallingCode(dialCode: "1", region: "CA", displayName: "Canada", nationalDigits: 10 ... 10),
        CallingCode(dialCode: "44", region: "GB", displayName: "United Kingdom", nationalDigits: 9 ... 10),
        CallingCode(dialCode: "49", region: "DE", displayName: "Germany", nationalDigits: 6 ... 13),
        CallingCode(dialCode: "33", region: "FR", displayName: "France", nationalDigits: 9 ... 9),
        CallingCode(dialCode: "34", region: "ES", displayName: "Spain", nationalDigits: 9 ... 9),
        CallingCode(dialCode: "39", region: "IT", displayName: "Italy", nationalDigits: 6 ... 11),
        CallingCode(dialCode: "41", region: "CH", displayName: "Switzerland", nationalDigits: 9 ... 9),
        CallingCode(dialCode: "31", region: "NL", displayName: "Netherlands", nationalDigits: 9 ... 9),
        CallingCode(dialCode: "46", region: "SE", displayName: "Sweden", nationalDigits: 7 ... 10),
        CallingCode(dialCode: "7", region: "RU", displayName: "Russia", nationalDigits: 10 ... 10),
        CallingCode(dialCode: "52", region: "MX", displayName: "Mexico", nationalDigits: 10 ... 10),
        CallingCode(dialCode: "55", region: "BR", displayName: "Brazil", nationalDigits: 10 ... 11),
        CallingCode(dialCode: "61", region: "AU", displayName: "Australia", nationalDigits: 9 ... 9),
        CallingCode(dialCode: "81", region: "JP", displayName: "Japan", nationalDigits: 9 ... 10),
        CallingCode(dialCode: "86", region: "CN", displayName: "China", nationalDigits: 11 ... 11),
        CallingCode(dialCode: "91", region: "IN", displayName: "India", nationalDigits: 10 ... 10),
        CallingCode(dialCode: "234", region: "NG", displayName: "Nigeria", nationalDigits: 8 ... 10),
        CallingCode(dialCode: "353", region: "IE", displayName: "Ireland", nationalDigits: 7 ... 9),
    ]

    /// The row whose dial code is the longest prefix of `digits` (calling codes are prefix-free, so at most one
    /// length matches), or nil when none does.
    public static func longestMatch(_ digits: some StringProtocol) -> CallingCode? {
        for length in stride(from: 3, through: 1, by: -1) where digits.count >= length {
            let head = String(digits.prefix(length))
            if let match = all.first(where: { $0.dialCode == head }) {
                return match
            }
        }
        return nil
    }
}
