#if DEBUG
    import MsgrDesign
    import SwiftUI

    /// DEBUG UI-test launches with the call fixture only (MSGR-8.6-IOS): what CallMinimizeUITests reads and drives that
    /// the app's own UI cannot show. `ui-test-peer-connections` labels how many peer connections the coordinator built
    /// through the fixture's factory (polled, like `UITestOpenURLProbeView`), and `ui-test-remote-hangup` makes the
    /// peer hang up the active call through the coordinator's receive entry (`UITestCallFixture.remoteHangup`). Both
    /// are invisible; neither exists in Release.
    struct UITestCallProbeView: View {
        static let countIdentifier = "ui-test-peer-connections"
        static let hangupIdentifier = "ui-test-remote-hangup"

        var body: some View {
            VStack(spacing: 0) {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let count = String(UITestCallFixture.peerConnectionsMade)
                    Text(count)
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .allowsHitTesting(false)
                        .accessibilityLabel(count)
                        .accessibilityIdentifier(Self.countIdentifier)
                }
                Button {
                    UITestCallFixture.remoteHangup()
                } label: {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel("Remote hangup")
                .accessibilityIdentifier(Self.hangupIdentifier)
            }
        }
    }
#endif
