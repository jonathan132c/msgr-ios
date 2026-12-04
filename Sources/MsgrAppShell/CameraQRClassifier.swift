import Foundation
import MsgrCameraFeature
import MsgrCore

/// A decoded QR code's text read with the EXISTING parsers only — no new format (MSGR-31.12-IOS) — in the ticket's
/// order: a desktop link code (MsgrCore's `LinkingQRPayload`, MSGR-7.3-IOS), a safety number code
/// (`SafetyNumberQRPayload`, MSGR-2.7-IOS), a group invite link (`GroupInviteLink`, MSGR-6.3-IOS), a username link
/// (`UsernameLinkPayload`, the Username screen's share link, MSGR-4.9-IOS); anything else is `.text`.
///
/// Pure: parsing a code never opens, follows, fetches or logs it. The shell re-parses a chip's code with this when it
/// is tapped, so a tap acts only on what the code itself says.
enum CameraQRCode: Equatable {
    case deviceLink(LinkingQRPayload)
    case safetyNumber(Data)
    case groupInvite(linkId: String)
    case username(Username)
    case text

    /// The scannable fingerprint's first field: a version-2 protobuf (`CombinedFingerprints.version = 2`, field 1,
    /// varint — LibSignalClient's `ScannableFingerprint.encoding`, docs/safety-numbers.md). Base64 alone matches far
    /// too much ordinary text ("abcd" decodes), so a code is a safety number only when its bytes start this way.
    static let scannablePrefix: [UInt8] = [0x08, 0x02]

    init(_ text: String, base: URL) {
        if let payload = try? LinkingQRPayload(text) {
            self = .deviceLink(payload)
        } else if let scannable = SafetyNumberQRPayload.decode(text), scannable.starts(with: Self.scannablePrefix) {
            self = .safetyNumber(scannable)
        } else if let linkId = Self.groupLinkId(text, base: base) {
            self = .groupInvite(linkId: linkId)
        } else if let username = UsernameLinkPayload.username(from: text, base: base) {
            self = .username(username)
        } else {
            self = .text
        }
    }

    /// The invite link id `text` carries under `base` (`GroupInviteLink`), or nil.
    private static func groupLinkId(_ text: String, base: URL) -> String? {
        URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { GroupInviteLink.linkId(from: $0, base: base) }
    }
}

/// The names a msgr code's chip reads (MSGR-31.12-IOS): "Add <name>", "Join <group>". Local only — naming a chip
/// never makes a request; nil falls back to the username itself, or "group".
protocol CameraQRNaming: Sendable {
    func contactName(for username: Username) async -> String?
    func groupName(linkId: String) async -> String?
}

/// Production naming: nothing is known locally about a code before it is acted on (no username → name index, and the
/// server has no invite preview route — JoinGroupResponse carries no name), so a username chip reads the username and
/// a group chip "Join group".
struct NoCameraQRNaming: CameraQRNaming {
    func contactName(for _: Username) async -> String? {
        nil
    }

    func groupName(linkId _: String) async -> String? {
        nil
    }
}

/// The camera's classifier (MSGR-31.12-IOS): one chip per decoded code. A `.text` code is answered without touching
/// `naming` or anything else, so a non-msgr code can never cause a request or an open.
struct CameraQRClassifier: CameraQRClassifying {
    /// A group chip's name when none is known: "Join group".
    static let unnamedGroup = "group"

    let base: URL
    let naming: any CameraQRNaming

    func chip(for text: String) async -> CameraQRChip {
        switch CameraQRCode(text, base: base) {
        case .deviceLink:
            return CameraQRChip(kind: .deviceLink, label: CameraPresenter.qrLinkDesktop, code: text)
        case .safetyNumber:
            return CameraQRChip(kind: .safetyNumber, label: CameraPresenter.qrVerifySafetyNumber, code: text)
        case let .groupInvite(linkId):
            let name = await naming.groupName(linkId: linkId) ?? Self.unnamedGroup
            return CameraQRChip(kind: .groupInvite, label: CameraPresenter.qrJoin(name), code: text)
        case let .username(username):
            let name = await naming.contactName(for: username) ?? username.value
            return CameraQRChip(kind: .username, label: CameraPresenter.qrAdd(name), code: text)
        case .text:
            return .text(text)
        }
    }
}
