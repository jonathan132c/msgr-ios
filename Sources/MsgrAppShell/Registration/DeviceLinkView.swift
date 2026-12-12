import MsgrAPI
import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

/// The iPad's first screen (MSGR-32.2-IOS): builds the link flow from the composition root and hands the stored
/// credential to the shell's ONE registration install (`onRegistered`), exactly like `RegistrationRootView` does on a
/// phone — so prekeys and delivery are the same code path.
struct DeviceLinkRootView: View {
    let onRegistered: (DeviceCredential) -> Void
    @State private var model: DeviceLinkModel?

    var body: some View {
        Group {
            if let model {
                DeviceLinkView(model: model)
            } else {
                DeviceLinkStyle.background.ignoresSafeArea()
            }
        }
        .task {
            if model == nil {
                let onRegistered = onRegistered
                let created = AppEnvironment.launch.makeDeviceLink { onRegistered($0) }
                model = created
                created.start()
            }
        }
    }
}

/// The link screen (design/msgr/DesktopLink.dc.html, title "Link this iPad to your phone"): the title, the body line,
/// three numbered steps and the 5-device / 45-day note beside the QR card ("Waiting for your phone", Show a new code).
/// The columns sit side by side in a regular size class and stack in compact — decided by the size class only, never
/// the device. Every visual value goes through `DeviceLinkStyle`; the whole screen is the sensitive `.deviceLinking`
/// screen (no screenshots while Block screenshots is on).
struct DeviceLinkView: View {
    let model: DeviceLinkModel
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        ScrollView {
            columns
                .frame(maxWidth: DeviceLinkStyle.maxWidth)
                .padding(DeviceLinkStyle.pagePadding)
                .frame(maxWidth: .infinity)
        }
        .background(DeviceLinkStyle.background.ignoresSafeArea())
        .accessibilityIdentifier("device-link-screen")
        .msgrSensitiveScreen(.deviceLinking)
        .onDisappear { model.stop() }
        .onChange(of: DeviceLinkPresenter.failureLine(model.state)) { previous, current in
            if let announcement = RegistrationAnnouncement.failure(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }

    @ViewBuilder
    private var columns: some View {
        if isRegular {
            HStack(alignment: .center, spacing: DeviceLinkStyle.columnGap) {
                textColumn.frame(maxWidth: .infinity, alignment: .leading)
                card.frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: DeviceLinkStyle.columnGap) {
                textColumn
                card
            }
        }
    }

    private var isRegular: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular
        #else
            false
        #endif
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: DeviceLinkStyle.textGap) {
            MsgrScreenTitle(text: DeviceLinkPresenter.title, identifier: "title-device-link")
            Text(DeviceLinkPresenter.body)
                .font(DeviceLinkStyle.bodyFont)
                .foregroundStyle(DeviceLinkStyle.bodyInk)
                .frame(maxWidth: DeviceLinkStyle.textMaxWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: DeviceLinkStyle.stepGap) {
                ForEach(Array(DeviceLinkPresenter.steps.enumerated()), id: \.offset) { index, step in
                    stepRow(number: index + 1, text: step)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("device-link-steps")
            note
        }
    }

    private func stepRow(number: Int, text: String) -> some View {
        HStack(spacing: DeviceLinkStyle.stepGap) {
            Text(String(number))
                .font(DeviceLinkStyle.stepBadgeFont)
                .foregroundStyle(DeviceLinkStyle.stepBadgeInk)
                .frame(minWidth: DeviceLinkStyle.stepBadgeSize, minHeight: DeviceLinkStyle.stepBadgeSize)
                .background(DeviceLinkStyle.stepBadgeFill, in: DeviceLinkStyle.stepBadgeShape)
                .accessibilityHidden(true)
            Text(text)
                .font(DeviceLinkStyle.stepFont)
                .foregroundStyle(DeviceLinkStyle.stepInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(text)")
    }

    private var note: some View {
        HStack(alignment: .top, spacing: DeviceLinkStyle.noteSpacing) {
            Image(systemName: DeviceLinkStyle.noteIcon)
                .resizable()
                .scaledToFit()
                .frame(width: DeviceLinkStyle.noteIconSize, height: DeviceLinkStyle.noteIconSize)
                .foregroundStyle(DeviceLinkStyle.noteIconInk)
                .accessibilityHidden(true)
            Text(DeviceLinkPresenter.note)
                .font(DeviceLinkStyle.noteFont)
                .foregroundStyle(DeviceLinkStyle.noteInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DeviceLinkStyle.notePadding)
        .frame(maxWidth: DeviceLinkStyle.textMaxWidth, alignment: .leading)
        .overlay(DeviceLinkStyle.noteShape.strokeBorder(
            DeviceLinkStyle.noteBorder,
            lineWidth: DeviceLinkStyle.noteBorderWidth
        ))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("device-link-note")
    }

    private var card: some View {
        VStack(spacing: DeviceLinkStyle.cardGap) {
            qrPlate
            if case let .failed(reason) = model.state {
                Text(DeviceLinkPresenter.failure(reason))
                    .font(DeviceLinkStyle.statusFont)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("device-link-error")
            } else {
                Text(DeviceLinkPresenter.status(model.state))
                    .font(DeviceLinkStyle.statusFont)
                    .accessibilityIdentifier("device-link-status")
            }
            Button(action: model.showNewCode) {
                Text(DeviceLinkPresenter.newCode)
                    .font(DeviceLinkStyle.buttonFont)
                    .padding(.horizontal, DeviceLinkStyle.buttonPadding)
                    .frame(minHeight: DeviceLinkStyle.buttonHeight)
                    .overlay(DeviceLinkStyle.buttonShape.strokeBorder(
                        DeviceLinkStyle.cardInk,
                        lineWidth: DeviceLinkStyle.buttonBorderWidth
                    ))
                    .msgrPressFill(in: DeviceLinkStyle.buttonShape, traceID: "device-link-new-code")
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(!model.canShowNewCode)
            .accessibilityIdentifier("device-link-new-code")
        }
        .foregroundStyle(DeviceLinkStyle.cardInk)
        .padding(DeviceLinkStyle.cardPadding)
        .frame(maxWidth: .infinity)
        .background(DeviceLinkStyle.cardFill, in: DeviceLinkStyle.cardShape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("device-link-card")
    }

    /// The QR symbol while a code is showing and drawable, else nil (the plate is then an empty tile).
    private var qrSymbol: CGImage? {
        guard case let .showing(text) = model.state else { return nil }
        return UsernameQRCode.image(for: text)
    }

    private var qrPlate: some View {
        ZStack {
            DeviceLinkStyle.qrTile
            if let symbol = qrSymbol {
                Image(decorative: symbol, scale: 1)
                    .renderingMode(.template)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(DeviceLinkStyle.qrModules)
                    .padding(DeviceLinkStyle.qrInset)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: DeviceLinkStyle.qrMaxSize)
        .clipShape(DeviceLinkStyle.qrShape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DeviceLinkPresenter.qrLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("device-link-qr")
        // An empty plate (connecting, failed, linking) is no image: the status / error line says what is happening.
        .accessibilityHidden(qrSymbol == nil)
    }
}
