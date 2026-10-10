/// As-you-type formatting for the number field: pure, so the rules are unit-tested on macOS.
///
/// Invariants: the output keeps only the input's ASCII digits (at most `E164.maxDigits`), led by "+" whenever there
/// is a digit (a typed "+" alone stays "+"); formatting is idempotent (`format(format(x)) == format(x)`), so
/// re-formatting on every keystroke never drifts. NANP (+1) renders "+1 (555) 010-1234", leaving the ")" off until a
/// fourth national digit exists so a backspace is never re-added; every other code renders "+<cc> " then the national
/// digits in groups of three.
public enum PhoneNumberFormatter {
    public static func format(_ partial: String) -> String {
        let digits = String(partial.filter { $0.isASCII && $0.isNumber }.prefix(E164.maxDigits))
        guard !digits.isEmpty else {
            // A lone "+" is the first keystroke of every number; erasing it would fight the user's typing.
            return partial.contains("+") ? "+" : ""
        }
        guard let code = CallingCode.longestMatch(digits) else { return "+" + digits }
        let national = Array(digits.dropFirst(code.dialCode.count))
        guard !national.isEmpty else { return code.prefix }
        if code.dialCode == "1" {
            return code.prefix + " " + nanp(national)
        }
        return code.prefix + " " + groups(national, size: 3).joined(separator: " ")
    }

    /// "(555", "(555) 010", "(555) 010-1234", then any overflow digits appended to the last group.
    private static func nanp(_ national: [Character]) -> String {
        let area = String(national.prefix(3))
        guard national.count > 3 else { return "(" + area }
        let exchange = String(national.dropFirst(3).prefix(3))
        guard national.count > 6 else { return "(" + area + ") " + exchange }
        return "(" + area + ") " + exchange + "-" + String(national.dropFirst(6))
    }

    private static func groups(_ characters: [Character], size: Int) -> [String] {
        stride(from: 0, to: characters.count, by: size).map { start in
            String(characters[start ..< min(start + size, characters.count)])
        }
    }
}
