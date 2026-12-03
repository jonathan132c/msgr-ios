#if canImport(UIKit) && os(iOS)
    import Foundation
    import Intents
    import SwiftUI
    import UIKit

    /// The share extension's production entry point (MSGR-28.4-IOS). The extension target's principal class is a thin
    /// subclass of this one (ShareExtension/ShareViewController.swift); the behaviour it hosts is the package's
    /// `SharePickerModel` / `SharePickerView` and `ShareFlow`, which `swift test` drives.
    ///
    /// Invariants:
    /// - It opens only the app's EXISTING encrypted store in the App Group container, keyed from the shared access
    ///   group's Keychain (`ShareExtensionEnvironment.production()`); without one the picker reads "Open msgr to finish
    ///   setting up" and nothing is written. The open runs off the main thread, in the picker's detached load
    ///   (`ShareStoreOpener`). With the stored App lock on (or unreadable) the picker lists nothing and reads
    ///   "App lock is on. Open msgr to share.", so nothing can be chosen or staged.
    /// - A refused or failed share (too large, the chat gone, …) is shown in the picker
    ///   (`SharePickerModel.shareFailed`), and the request is cancelled only when the user dismisses that notice.
    /// - Choosing a conversation hands the extension context's providers to `ShareFlow` → `ShareOutbox`, the ONE
    ///   hand-off path; nothing is sent from here (no MsgrAPI in this module).
    /// - MSGR-28.1-IOS: launched from a direct-share suggestion (the context's `INSendMessageIntent`), the donated
    ///   conversation id is resolved off the main thread (`ShareIntentResolution`); a conversation the picker would
    ///   list skips the picker into that SAME `ShareFlow` → `ShareOutbox` path, anything else (unknown, gone, blocked,
    ///   App lock on, no store) shows the picker exactly as without a suggestion.
    /// - Cancel calls `cancelRequest` with nothing read or written; a memory warning aborts a running share (its sealed
    ///   file deleted, no row written) and the request is cancelled. The extension context is answered exactly once.
    /// - Nothing here logs.
    open class ShareExtensionCore: UIViewController {
        private let environment: ShareExtensionEnvironment
        private var flow: ShareFlow?
        private var answered = false

        /// The real extension: the production environment.
        public init() {
            environment = .production()
            super.init(nibName: nil, bundle: nil)
        }

        public required init?(coder: NSCoder) {
            environment = .production()
            super.init(coder: coder)
        }

        override open func viewDidLoad() {
            super.viewDidLoad()
            // The store is opened by the picker's detached load, never here on the main thread (Keychain read,
            // SQLCipher key, migrator, and up to the busy timeout behind another process's lock).
            let opener = ShareStoreOpener(environment)
            let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
                .flatMap { $0.attachments ?? [] }
            // MSGR-28.1-IOS: a tapped direct-share suggestion carries the donated conversation id.
            guard let identifier = (extensionContext?.intent as? INSendMessageIntent)?.conversationIdentifier else {
                showPicker(opener: opener, providers: providers)
                return
            }
            Task { @MainActor [weak self] in
                // Resolving opens the store: off the main thread, like the picker's load.
                let route = await Task.detached { ShareIntentResolution.route(identifier: identifier, opener: opener) }
                    .value
                guard let self else { return }
                if case let .direct(conversationID) = route, let parts = opener.opened {
                    shareDirectly(to: conversationID, parts: parts, opener: opener, providers: providers)
                } else {
                    showPicker(opener: opener, providers: providers)
                }
            }
        }

        /// MSGR-28.1-IOS: the picker skipped — the SAME `ShareFlow` → `ShareOutbox` hand-off a chosen row runs. A
        /// refused or failed share is shown in the picker's notice, as after a choice.
        private func shareDirectly(
            to conversationID: String,
            parts: ShareExtensionParts,
            opener: ShareStoreOpener,
            providers: [NSItemProvider]
        ) {
            let flow = ShareFlow(outbox: parts.outbox, providers: providers)
            self.flow = flow
            Task { @MainActor [weak self] in
                let outcome = await flow.send(to: conversationID)
                guard let self else { return }
                if case let .failed(error) = outcome, error != .cancelled {
                    showPicker(opener: opener, providers: providers).shareFailed(error)
                } else {
                    finish(outcome)
                }
            }
        }

        @discardableResult
        private func showPicker(opener: ShareStoreOpener, providers: [NSItemProvider]) -> SharePickerModel {
            // The stored App lock gates the list (unreadable = locked), as it gates the Notification Service
            // Extension's preview.
            let model = SharePickerModel(
                conversations: { try opener.parts().conversations },
                preferences: { try opener.parts().preferences.read() }
            )
            model.onCancel = { [weak self] in self?.finish(self?.flow?.cancel() ?? .cancelled) }
            model.onDismiss = { [weak self] in self?.finish(.cancelled) }
            model.onChoose = { [weak self, weak model] conversationID in
                // A row is choosable only once the load opened the store, so this reads the settled result.
                guard let self, let parts = opener.opened else {
                    model?.shareFailed(.failed)
                    return
                }
                let flow = ShareFlow(outbox: parts.outbox, providers: providers)
                self.flow = flow
                Task { @MainActor [weak self, weak model] in
                    let outcome = await flow.send(to: conversationID)
                    if case let .failed(error) = outcome, error != .cancelled, let model {
                        // Tell the user why; the request is answered when they dismiss the notice.
                        model.shareFailed(error)
                    } else {
                        self?.finish(outcome)
                    }
                }
            }
            embed(UIHostingController(rootView: SharePickerView(model: model)))
            return model
        }

        override open func didReceiveMemoryWarning() {
            super.didReceiveMemoryWarning()
            // The system may end the extension next: stop a running share so it leaves no sealed file behind.
            flow?.abort()
        }

        private func embed(_ hosting: UIViewController) {
            addChild(hosting)
            hosting.view.frame = view.bounds
            hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(hosting.view)
            hosting.didMove(toParent: self)
        }

        private func finish(_ outcome: ShareOutcome) {
            guard !answered else { return }
            answered = true
            switch outcome {
            case .sent:
                extensionContext?.completeRequest(returningItems: nil)
            case .cancelled, .aborted, .failed:
                extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
    }
#endif
