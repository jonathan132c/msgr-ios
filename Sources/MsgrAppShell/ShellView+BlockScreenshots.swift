import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

extension View {
    /// Publishes the persisted Block screenshots preference as `msgrBlockScreenshots` for every `.msgrSensitiveScreen`
    /// below (MSGR-4.8-IOS; `true`, protected, until the Privacy model loads) and, since MSGR-33.10-IOS, the action a
    /// locked chat's "Turn on Block screenshots" runs as `msgrEnableBlockScreenshots`: the Privacy row's own write on
    /// the SAME `PrivacySettingsModel`, so the preference is saved and the chat unlocks at once.
    func blockScreenshotsEnvironment(_ privacy: PrivacySettingsModel?) -> some View {
        environment(\.msgrBlockScreenshots, privacy?.preferences.blockScreenshots ?? true)
            .environment(\.msgrEnableBlockScreenshots) { privacy?.setBlockScreenshots(true) }
    }
}
