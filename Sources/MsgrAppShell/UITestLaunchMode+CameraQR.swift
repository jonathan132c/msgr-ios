#if DEBUG
    import Foundation
    import MsgrCameraFeature
    import MsgrChatsFeature
    import MsgrConversationFeature
    import MsgrCore
    import MsgrSettingsFeature

    /// DEBUG builds only (MSGR-31.12-IOS): `-msgr-ui-test-camera qr-link|qr-username|qr-group|qr-group-expired|
    /// qr-safety|qr-url` is the granted `fixture` camera whose frame source decodes ONE QR image of a scripted code
    /// (UITestCameraQRFrame renders it, Core Image reads it back), plus the
    /// scripted lookups a chip's tap needs — a UI-test launch has no network. The codes are the real formats the
    /// classifier parses (a linking code, `<base>/u/mara.42`, `<base>/g/<32 hex>`, the fixture safety number's QR text,
    /// an https URL); the chips read "Add Mara Okafor" and "Join Tenants Union" because this fixture names them (the
    /// seeded artboard's Mara Okafor conversation and Tenants Union group). Compiled out of Release.
    /// MSGR-11.218-IOS: `qr-safety-pending` is the safety number code whose comparison never answers, so a test sees
    /// the chip while its tap is still being answered.
    enum UITestCameraQRFixture: String {
        case link = "qr-link"
        case username = "qr-username"
        case group = "qr-group"
        case groupExpired = "qr-group-expired"
        case safety = "qr-safety"
        case safetyPending = "qr-safety-pending"
        case url = "qr-url"

        static let contactName = "Mara Okafor"
        static let contactConversationID = "mara-okafor"
        static let groupName = "Tenants Union"
        static let groupLinkId = "0123456789abcdef0123456789abcdef"
        static let expiredGroupLinkId = "fedcba9876543210fedcba9876543210"
        static let linkAddress = "ui-test-address"

        /// The fixture asked for by this launch, or nil.
        static func requested(arguments: [String] = ProcessInfo.processInfo.arguments) -> UITestCameraQRFixture? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: UITestCameraFixture.argument),
                  arguments.indices.contains(index + 1)
            else { return nil }
            return UITestCameraQRFixture(rawValue: arguments[index + 1])
        }

        /// The code drawn into the fixture's QR image, which the fixture frame source decodes.
        var code: String {
            let base = AppEnvironment.launch.baseURL
            switch self {
            case .link:
                return LinkingQRPayload.text(
                    address: Self.linkAddress,
                    publicKey: Data([LinkingQRPayload.publicKeyType] + Array(repeating: 0x11, count: 32))
                )
            case .username:
                return base.appending(path: "u").appending(component: "mara.42").absoluteString
            case .group:
                return base.appending(path: "g").appending(component: Self.groupLinkId).absoluteString
            case .groupExpired:
                return base.appending(path: "g").appending(component: Self.expiredGroupLinkId).absoluteString
            case .safety, .safetyPending:
                return SafetyNumberQRPayload.encode(FixtureSafetyNumbers.scannable)
            case .url:
                return "https://example.com/x"
            }
        }

        /// The camera's QR actions for this launch: the fixture's names and lookups, the UI-test device service for
        /// linking (no server), the real `CameraQRActions` logic.
        @MainActor
        func actions(
            base: URL,
            makeLinkedDevices: LinkedDevicesFactory?,
            makeConversation: ConversationFactory?,
            pasteboard: any UsernamePasteboard
        ) -> CameraQRActions {
            let devices: LinkedDevicesFactory = makeLinkedDevices ?? {
                LinkedDevicesModel(listing: AppEnvironment.uiTestDevices, linking: AppEnvironment.uiTestDevices)
            }
            return CameraQRActions(
                base: base,
                naming: Naming(),
                makeLinkedDevices: devices,
                openContact: { _ in .opened(conversationID: Self.contactConversationID) },
                makeConversation: makeConversation,
                groupInvites: Joining(),
                safetyNumbers: SafetyNumbers(answers: self != .safetyPending),
                pasteboard: pasteboard
            )
        }

        struct Naming: CameraQRNaming {
            func contactName(for _: Username) async -> String? {
                UITestCameraQRFixture.contactName
            }

            func groupName(linkId _: String) async -> String? {
                UITestCameraQRFixture.groupName
            }
        }

        /// The expired link answers like a 410; any other is a pending join.
        struct Joining: GroupInviteJoining {
            func join(linkId: String) async -> GroupInviteJoinResult {
                linkId == UITestCameraQRFixture.expiredGroupLinkId ? .expired : .pending
            }
        }

        /// The fixture safety number matches Mara Okafor; anything else matches nobody. Unless it `answers`, the
        /// comparison waits for as long as the launch runs (`qr-safety-pending`).
        struct SafetyNumbers: SafetyNumberScanning {
            let answers: Bool

            func match(scanned: Data) async -> CameraSafetyNumberResult {
                guard answers else {
                    try? await Task.sleep(for: .seconds(3600))
                    return .unavailable
                }
                return scanned == FixtureSafetyNumbers.scannable
                    ? .match(name: UITestCameraQRFixture.contactName) : .noMatch
            }
        }
    }
#endif
