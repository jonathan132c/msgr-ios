import Foundation
import MsgrAPI
import MsgrCameraFeature
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import MsgrRegistration
import MsgrSettingsFeature

/// What comparing a camera-scanned safety number code against this account's conversations found (MSGR-31.12-IOS).
enum CameraSafetyNumberResult: Equatable, Sendable {
    /// The code is the safety number this device computes with `name`: no one sits between you.
    case match(name: String)
    /// It is nobody's safety number here (or not a fingerprint at all).
    case noMatch
    /// The comparison could not run against every conversation (the store could not be read, or there were more than
    /// the scan limit): neither a match nor a mismatch.
    case unavailable
}

/// The safety number comparison behind a camera chip: `LiveSafetyNumbers` in production. Compare never writes.
protocol SafetyNumberScanning: Sendable {
    func match(scanned: Data) async -> CameraSafetyNumberResult
}

/// A one-screen answer the camera shows for a tapped chip: the safety number result, or why a username link opened
/// nothing. Static copy; never the scanned text.
struct CameraQRResult: Equatable {
    let title: String
    let message: String?
    let identifier: String

    static func safetyNumber(_ result: CameraSafetyNumberResult) -> CameraQRResult {
        switch result {
        case let .match(name):
            CameraQRResult(
                title: "Safety numbers match",
                message: "Your safety number with \(name) matches. Mark it as verified in their profile.",
                identifier: "camera-qr-safety-match"
            )
        case .noMatch:
            CameraQRResult(
                title: "Safety numbers don't match",
                message: "This code isn't the safety number of anyone you chat with.",
                identifier: "camera-qr-safety-mismatch"
            )
        case .unavailable:
            CameraQRResult(
                title: "Couldn't check the safety number",
                message: "The comparison didn't run. Try again, or compare it in your contact's profile.",
                identifier: "camera-qr-safety-unavailable"
            )
        }
    }

    static let usernameNotFound = CameraQRResult(
        title: "No one has that username", message: nil, identifier: "camera-qr-username-not-found"
    )
    static let usernameFailed = CameraQRResult(
        title: "Couldn't look up that username",
        message: "Check your connection and try again.",
        identifier: "camera-qr-username-failed"
    )
}

/// Where a tapped msgr chip leads (MSGR-31.12-IOS).
enum CameraQRDestination: Identifiable {
    /// The Linked devices screen with the MSGR-7.3-IOS "Link this device?" confirmation already up. Nothing has been
    /// sent: only its Link button links.
    case linkDevice(LinkedDevicesModel)
    /// MSGR-11.218-IOS: "<chip label>?" with Add for a username link. Nothing has been looked up or created: only Add
    /// runs the lookup (`CameraQRActions.confirmContact`).
    case confirmContact(Username, label: String)
    /// The contact's profile (MSGR-18.2-IOS) over the direct conversation the username link opened.
    case contact(ContactProfileModel, conversationID: String)
    /// The group preview with Join (or "This invite has expired").
    case groupInvite(GroupInvitePreviewModel)
    case result(CameraQRResult)

    var id: String {
        switch self {
        case let .linkDevice(model): "link-\(ObjectIdentifier(model).hashValue)"
        case let .confirmContact(username, _): "confirm-\(username.value)"
        case let .contact(_, conversationID): "contact-\(conversationID)"
        case let .groupInvite(model): "group-\(model.id)"
        case let .result(result): "result-\(result.identifier)"
        }
    }
}

/// The camera's QR actions (MSGR-31.12-IOS), composed by the shell: the classifier the camera names codes with, and
/// what a chip's tap or a `.text` chip's Copy does.
///
/// Invariants:
/// - A tap re-parses the chip's code (`CameraQRCode`) and acts on that alone.
/// - A desktop link code only raises the Linked devices confirmation (`LinkedDevicesModel.scanned`): NOTHING is sent
///   until its Link button is confirmed, so a planted code can never link silently.
/// - MSGR-11.218-IOS: a username link likewise only asks "Add …?" (`.confirmContact`): its tap looks nothing up and
///   creates nothing; the lookup that opens (creating when needed) the direct conversation runs only on Add, so a
///   planted code never leaves a stored conversation behind on one tap.
/// - A `.text` code leads nowhere: no destination, no open, no request. Copy puts it on the pasteboard local-only, for
///   `copyExpiry`, like the Username screen's Copy.
@MainActor
struct CameraQRActions {
    /// How long a copied code stays on the pasteboard (the Username screen's 60 s).
    static let copyExpiry: TimeInterval = UsernameModel.copyExpiry

    let base: URL
    let naming: any CameraQRNaming
    let makeLinkedDevices: LinkedDevicesFactory?
    /// Opens (creating when needed) the direct conversation a username points at: New message's lookup (MSGR-4.9-IOS).
    /// Called only from `confirmContact`, i.e. after Add (MSGR-11.218-IOS).
    let openContact: @MainActor (Username) async -> UsernameLookupOutcome
    let makeConversation: ConversationFactory?
    let groupInvites: any GroupInviteJoining
    let safetyNumbers: any SafetyNumberScanning
    let pasteboard: any UsernamePasteboard

    var classifier: CameraQRClassifier {
        CameraQRClassifier(base: base, naming: naming)
    }

    /// Where `chip`'s tap leads, or nil (a `.text` chip, or a screen this launch cannot build).
    func destination(for chip: CameraQRChip) async -> CameraQRDestination? {
        switch CameraQRCode(chip.code, base: base) {
        case .deviceLink:
            guard let makeLinkedDevices else { return nil }
            let model = makeLinkedDevices()
            // Parses the code and raises "Link this device?" — sends nothing (MSGR-11.37-IOS).
            model.scanned(chip.code)
            return .linkDevice(model)
        case let .username(username):
            // Asks first: no lookup, no conversation before Add (MSGR-11.218-IOS).
            return .confirmContact(username, label: chip.label)
        case let .groupInvite(linkId):
            let name = await naming.groupName(linkId: linkId)
            return .groupInvite(GroupInvitePreviewModel(linkId: linkId, name: name, joining: groupInvites))
        case let .safetyNumber(scanned):
            return await .result(.safetyNumber(safetyNumbers.match(scanned: scanned)))
        case .text:
            return nil
        }
    }

    /// Add on a username link's "Add …?" (MSGR-11.218-IOS): the lookup that opens — creating when needed — the direct
    /// conversation, then its contact profile; or why it opened nothing. Nil when this launch cannot build the screen.
    func confirmContact(_ username: Username) async -> CameraQRDestination? {
        switch await openContact(username) {
        case let .opened(conversationID):
            guard let makeConversation else { return nil }
            let profile = ContactProfileModel(conversation: makeConversation(conversationID))
            return .contact(profile, conversationID: conversationID)
        case .notFound:
            return .result(.usernameNotFound)
        case .failed:
            return .result(.usernameFailed)
        }
    }

    /// A `.text` chip's Copy: the code's text, local-only and expiring.
    func copy(_ text: String) {
        pasteboard.copy(text, expiresAfter: Self.copyExpiry, localOnly: true)
    }
}

@MainActor
extension LaunchState {
    /// The camera's QR actions (MSGR-31.12-IOS) for a registered launch, over the shell's chat list and its Linked
    /// devices / conversation factories; nil before registration.
    func cameraQR(
        _ chatList: ChatListModel?,
        _ makeLinkedDevices: LinkedDevicesFactory?,
        _ makeConversation: ConversationFactory?
    ) -> CameraQRActions? {
        guard case let .registered(credential) = self else { return nil }
        return AppEnvironment.launch.makeCameraQR(
            credential: credential,
            chatList: chatList,
            makeLinkedDevices: makeLinkedDevices,
            makeConversation: makeConversation
        )
    }
}

@MainActor
extension AppEnvironment {
    /// The camera's QR actions for the registered `credential` (MSGR-31.12-IOS): Linked devices through `privacy`'s
    /// factory, usernames through `chatList`'s New message lookup, groups through `LiveConversationMessaging`, safety
    /// numbers through `LiveSafetyNumbers`. A DEBUG launch with a `-msgr-ui-test-camera qr-*` fixture gets scripted
    /// names and lookups instead (UITestLaunchMode+CameraQR.swift): it never reaches a server.
    func makeCameraQR(
        credential: DeviceCredential,
        chatList: ChatListModel?,
        makeLinkedDevices: LinkedDevicesFactory?,
        makeConversation: ConversationFactory?
    ) -> CameraQRActions {
        #if DEBUG
            if let fixture = UITestCameraQRFixture.requested() {
                UITestCameraQRFrame.warmUp()
                return fixture.actions(
                    base: baseURL, makeLinkedDevices: makeLinkedDevices, makeConversation: makeConversation,
                    pasteboard: Self.makePasteboard()
                )
            }
        #endif
        let open: @MainActor (Username) async -> UsernameLookupOutcome = { [weak chatList] username in
            await chatList?.openConversation(username: username.value) ?? .failed
        }
        return CameraQRActions(
            base: baseURL,
            naming: NoCameraQRNaming(),
            makeLinkedDevices: makeLinkedDevices,
            openContact: open,
            makeConversation: makeConversation,
            groupInvites: LiveGroupInviteJoining(environment: self, credential: credential),
            safetyNumbers: LiveSafetyNumbers(database: database, keychain: keychain, credential: credential),
            pasteboard: Self.makePasteboard()
        )
    }
}
