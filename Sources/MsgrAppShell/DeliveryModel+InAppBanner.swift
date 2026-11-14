import Foundation
import MsgrStorage

extension DeliveryModel {
    /// Inactivity suppresses and clears the overlay without changing the socket's existing background grace.
    func sceneActivity(_ active: Bool) {
        var context = inAppBanner.context
        context.active = active
        inAppBanner.updateContext(context)
    }

    var bannerContext: InAppBannerContext {
        var context = inAppBanner.context
        context.requiresAuthentication = appLock?.requiresAuthentication ?? true
        context.callShowing = calls?.screen != nil
        return context
    }

    /// Signing out: leave the tab shell and drop any shown or pending banner content (never replayed).
    func endBannerSession() {
        sceneActivity(false)
        inAppBanner.invalidateContent()
    }

    /// Uses the committed row from the same decrypt outcome as LocalMessageNotifier. No profile wait on this path.
    /// Started, never awaited, like the incoming cue: the decision must not hold the coordinator's ack.
    func foregroundMessage(messageID: String) {
        guard let messages = parts?.messages else { return }
        inAppBanner.updateContext(bannerContext)
        let previews = messagePreviews
        let localAci = localAci
        inAppBanner.receive(messageID: messageID, lookup: {
            await Task.detached {
                let before = previews() == true
                let message = try? messages.inAppBannerMessage(
                    messageID: messageID, localAci: localAci, previewsOn: before
                )
                // A preference changed during the lookup: the final read may only REMOVE permission.
                return (message, before && previews() == true)
            }.value
        }, revalidate: { [weak self] in self?.bannerContext ?? InAppBannerContext() })
    }
}
