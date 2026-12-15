import SwiftUI

/// Leaving the registered state: re-registering (MSGR-4.4-IOS) and the linked iPad's unlink (MSGR-32.8-IOS) stop and
/// drop the same services through ONE routine, and differ only in what happens around it.
@MainActor
extension ShellView {
    /// Both registration and recovery build the existing account's normal services exactly once.
    func reregister() async {
        StartupTrace.record(.reregisterRequested)
        await tearDownAccountServices(clearingPushToken: true) {
            AppEnvironment.launch.credentialStore.clear()
        }
        route = .needsRegistration
    }

    /// Stops and drops every service of the registered account; the caller then changes the route. Re-registering and
    /// the linked iPad's unlink share it; `beforeDropping` runs once delivery has stopped and before the screens'
    /// models go (the re-register path clears the registration there; the unlink path's wipe owns the Keychain, so it
    /// passes nothing). `clearingPushToken` false skips the server call an unlinked device could only get a 401 for.
    func tearDownAccountServices(
        clearingPushToken: Bool,
        beforeDropping: () -> Void = {}
    ) async {
        historyImport?.stop() // MSGR-32.14-IOS: the held decision, its socket and keys go with the account.
        historyImport = nil
        await calls?.stop()
        await delivery?.signOut(clearingPushToken: clearingPushToken)
        NotificationRoute.shared.clear()
        delivery = nil
        foregroundStarted = false
        beforeDropping()
        AppEnvironment.launch.forgetOnboardingSettled()
        preKeySetup = nil
        chatList?.stop()
        chatList = nil
        expiryJob?.deactivate()
        expiryJob = nil
        stories?.stop()
        stories = nil
        storyExpiryJob?.deactivate()
        storyExpiryJob = nil
        if let reporter = screenshotLockReporter {
            Task { await reporter.deactivate() }
        }
        screenshotLockReporter = nil
        appLock = nil
        privacy = nil
        calls = nil
        callHistory?.stop()
        callHistory = nil
        onboarding = nil
        shell = ShellState()
        CallPresentation.current = nil
    }

    /// Finishes a wipe an earlier run left (the launch found its marker) OFF the main thread, then lets the launch
    /// route: the placeholder stays up meanwhile, and `retryLaunch` reads the launch state only once the erase is done.
    func resumeUnlinkWipe() async {
        guard resumingUnlinkWipe else { return }
        await Task.detached { AppEnvironment.launch.resumePendingUnlinkWipe() }.value
        resumingUnlinkWipe = false
    }

    /// Hands the ONE `DeviceUnlink` the two things only this view can do — stop every service of the account, then show
    /// the link screen (`route` goes to `.needsRegistration`, whose entry on an iPad is the link screen). Called when
    /// the view first appears and when a registration installs a new coordinator.
    func wireUnlink() {
        guard let unlink else { return }
        unlink.stopServices = {
            await tearDownAccountServices(clearingPushToken: false)
        }
        unlink.presentLinkScreen = {
            self.unlink = nil
            route = .needsRegistration
        }
    }
}
