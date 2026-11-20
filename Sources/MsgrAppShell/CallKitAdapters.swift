#if os(iOS)
    import AVFoundation
    @preconcurrency import CallKit
    import Foundation
    import UIKit

    /// CallKit behind `CallSystemReporting` (MSGR-8.5-IOS, iOS only): one `CXProvider` and one `CXCallController`.
    /// It only translates — every decision is `CallKitBridge`'s, resolved per callback through `CallKitHub` (rebuilt
    /// after an account teardown). The configuration keeps calls OUT of the system Recents list (which iCloud syncs),
    /// carries the app icon as the in-call button image and uses the system ringtone; handles are generic and carry
    /// only the local conversation title. Nothing here logs.
    @MainActor
    final class CallKitProviderAdapter: NSObject, CallSystemReporting {
        private let provider: CXProvider
        private let controller = CXCallController()

        override init() {
            provider = CXProvider(configuration: Self.configuration())
            super.init()
            // nil: delegate callbacks arrive on the main queue (the bridge is main-actor bound).
            provider.setDelegate(self, queue: nil)
        }

        /// One 1:1 call at a time, audio or video, never in Recents; the app icon as the template image and the
        /// system ringtone (`ringtoneSound` nil).
        static func configuration() -> CXProviderConfiguration {
            let configuration = CXProviderConfiguration()
            configuration.supportsVideo = true
            configuration.maximumCallGroups = 1
            configuration.maximumCallsPerCallGroup = 1
            configuration.supportedHandleTypes = [.generic]
            configuration.includesCallsInRecents = false
            configuration.iconTemplateImageData = appIconData()
            configuration.ringtoneSound = nil
            return configuration
        }

        /// The installed app icon (asset catalog `AppIcon`) as PNG, or nil when it cannot be loaded.
        private static func appIconData() -> Data? {
            let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
            let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
            let names = [(primary?["CFBundleIconFiles"] as? [String])?.last, primary?["CFBundleIconName"] as? String]
            for case let name? in names {
                if let image = UIImage(named: name) {
                    return image.pngData()
                }
            }
            return nil
        }

        private var actions: (any CallSystemActionHandling)? {
            CallKitHub.resolve()
        }

        // MARK: CallSystemReporting

        func reportIncoming(_ uuid: UUID, update: CallSystemUpdate) {
            provider.reportNewIncomingCall(with: uuid, update: Self.callUpdate(update)) { [weak self] error in
                guard let error else { return }
                // A duplicate report (a repeated VoIP push) leaves the call already shown alone.
                if (error as? CXErrorCodeIncomingCallError)?.code == .callUUIDAlreadyExists {
                    return
                }
                Task { @MainActor in self?.actions?.systemRefused(uuid) }
            }
        }

        /// A VoIP push while no bridge can be built (no readable credential, e.g. a locked phone's cold launch):
        /// PushKit still requires a report, so a placeholder is shown and ended at once.
        func reportUnavailable() {
            let uuid = UUID()
            let update = CallSystemUpdate(displayName: CallKitBridge.placeholderName, hasVideo: false)
            provider.reportNewIncomingCall(with: uuid, update: Self.callUpdate(update)) { [weak self] _ in
                Task { @MainActor in self?.reportEnded(uuid, reason: .failed) }
            }
        }

        func reportUpdate(_ uuid: UUID, update: CallSystemUpdate) {
            provider.reportCall(with: uuid, updated: Self.callUpdate(update))
        }

        func requestStart(_ uuid: UUID, update: CallSystemUpdate) {
            let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .generic, value: update.displayName))
            action.isVideo = update.hasVideo
            controller.request(CXTransaction(action: action)) { [weak self] error in
                guard error != nil else { return }
                Task { @MainActor in self?.actions?.systemRefused(uuid) }
            }
        }

        func reportConnected(_ uuid: UUID) {
            provider.reportOutgoingCall(with: uuid, connectedAt: nil)
        }

        func reportEnded(_ uuid: UUID, reason: CallSystemEndReason) {
            let ended: CXCallEndedReason = switch reason {
            case .failed: .failed
            case .remoteEnded: .remoteEnded
            case .unanswered: .unanswered
            }
            provider.reportCall(with: uuid, endedAt: nil, reason: ended)
        }

        func requestMuted(_ muted: Bool, uuid: UUID) {
            request(CXSetMutedCallAction(call: uuid, muted: muted), fallback: nil)
        }

        func requestAnswer(_ uuid: UUID) {
            request(CXAnswerCallAction(call: uuid), fallback: .answer(uuid))
        }

        func requestEnd(_ uuid: UUID) {
            request(CXEndCallAction(call: uuid), fallback: .end(uuid))
        }

        /// Requests `action`; when the system refuses it, `fallback` is performed directly so the user's tap still
        /// acts.
        private func request(_ action: CXCallAction, fallback: CallSystemAction?) {
            controller.request(CXTransaction(action: action)) { [weak self] error in
                guard error != nil, let fallback else { return }
                Task { @MainActor in _ = self?.actions?.perform(fallback) }
            }
        }

        private static func callUpdate(_ value: CallSystemUpdate) -> CXCallUpdate {
            let update = CXCallUpdate()
            update.localizedCallerName = value.displayName
            update.hasVideo = value.hasVideo
            update.supportsHolding = false
            update.supportsGrouping = false
            update.supportsUngrouping = false
            update.supportsDTMF = false
            return update
        }
    }

    extension CallKitProviderAdapter: @preconcurrency CXProviderDelegate {
        func providerDidReset(_: CXProvider) {
            actions?.providerDidReset()
        }

        func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
            guard actions?.perform(.start(action.callUUID)) == true else {
                action.fail()
                return
            }
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
            action.fulfill()
        }

        func provider(_: CXProvider, perform action: CXAnswerCallAction) {
            complete(action, actions?.perform(.answer(action.callUUID)))
        }

        func provider(_: CXProvider, perform action: CXEndCallAction) {
            complete(action, actions?.perform(.end(action.callUUID)))
        }

        func provider(_: CXProvider, perform action: CXSetMutedCallAction) {
            complete(action, actions?.perform(.setMuted(action.callUUID, action.isMuted)))
        }

        func provider(_: CXProvider, didActivate _: AVAudioSession) {
            actions?.systemAudioActivated()
        }

        func provider(_: CXProvider, didDeactivate _: AVAudioSession) {
            actions?.systemAudioDeactivated()
        }

        private func complete(_ action: CXAction, _ handled: Bool?) {
            if handled == true {
                action.fulfill()
            } else {
                action.fail()
            }
        }
    }

    /// Installs the system call UI once per process (MSGR-8.5-IOS), from `MsgrAppDelegate`'s launch: the CallKit
    /// provider, then the PushKit registry — at EVERY launch, registered or not, because a VoIP push that is not
    /// reported to CallKit gets the app terminated (and its pushes eventually withheld). Never in a DEBUG UI-test
    /// launch (no CallKit, no network).
    @MainActor
    enum CallKitSystem {
        private static var adapter: CallKitProviderAdapter?
        private static var pushes: VoIPPushCoordinator?

        static func install() {
            #if DEBUG
                if UITestLaunchMode.isActive() {
                    return
                }
            #endif
            guard adapter == nil else { return }
            let adapter = CallKitProviderAdapter()
            self.adapter = adapter
            CallKitHub.reporter = adapter
            CallMedia.useSystemAudioActivation()
            pushes = VoIPPushCoordinator(router: VoIPPushRouter(
                slot: CallKitHub.slot, reporter: adapter, lifecycle: DeliveryHub.lifecycle
            ))
            // Background-only launches resolve inside the protected push, before any scene services exist.
            if UIApplication.shared.applicationState != .background {
                _ = CallKitHub.resolve()
            }
        }
    }
#endif
