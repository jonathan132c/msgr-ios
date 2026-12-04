import Foundation

/// What a QR code the camera decoded turned out to be (MSGR-31.12-IOS). The camera module links only MsgrCore and
/// MsgrDesign, so it never parses a msgr payload itself: the shell's classifier (`CameraQRClassifying`) decides, with
/// the existing parsers, in this order — a desktop link code, a safety number code, a group invite link, a username
/// link — and anything else is `.text`.
public enum CameraQRKind: String, Sendable {
    /// A desktop / tablet linking code (MSGR-7.3-IOS): "Link this desktop" opens the link confirm sheet.
    case deviceLink
    /// A username link (MSGR-4.9-IOS): "Add <name>" opens the contact's profile with Message.
    case username
    /// A group invite link (MSGR-6.3-IOS): "Join <group>" opens the group preview.
    case groupInvite
    /// A safety number code (MSGR-2.7-IOS): "Verify safety number" runs the comparison.
    case safetyNumber
    /// Any other code: its text with Copy only. Never opened, followed or fetched.
    case text
}

/// The chip drawn above the zoom pills for a decoded QR code. `code` is the decoded text, held in memory only for the
/// tap (the shell re-parses it then); it is never logged or written.
public struct CameraQRChip: Equatable, Sendable {
    public let kind: CameraQRKind
    /// What the chip reads: "Link this desktop", "Add Mara Okafor", … or, for `.text`, the code's own text.
    public let label: String
    public let code: String

    public init(kind: CameraQRKind, label: String, code: String) {
        self.kind = kind
        self.label = label
        self.code = code
    }

    /// Whether the chip itself is a button that opens the code's action. A `.text` chip is not: it offers Copy only.
    public var opens: Bool {
        kind != .text
    }

    /// The `.text` chip for `code`: its own text with Copy, nothing else.
    public static func text(_ code: String) -> CameraQRChip {
        CameraQRChip(kind: .text, label: code, code: code)
    }
}

/// The shell's QR classifier seam (MSGR-31.12-IOS). It must be side-effect-free for anything it does not recognise as a
/// msgr code: a `.text` answer opens nothing and makes no request.
public protocol CameraQRClassifying: Sendable {
    /// The chip for a decoded code's `text`.
    func chip(for text: String) async -> CameraQRChip
}
