import Foundation
import MsgrDesign
import SwiftUI

/// MSGR-32.15-IOS: the Linked devices screen of a linked device — a header (Back and the title), then ONE "This iPad"
/// card with this device's own name, "Linked <date>" and "Last active <relative>" (`linked-devices-this-device`), or
/// "no longer linked" when the account's list does not contain it. No Link new device, no list, no scanner and no
/// swipe to unlink: only the phone links and unlinks. Every visual value comes from `LinkedDevicesStyle`, every string
/// from `LinkedDevicesPresenter` and the model.
struct LinkedDevicesThisDeviceView: View {
    let model: LinkedDevicesModel
    let onBack: @MainActor () -> Void
    let now: () -> Date
    let calendar: Calendar
    let locale: Locale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let notice = model.notice {
                Text(notice.message)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.noticeFace, LinkedDevicesStyle.noticeSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LinkedDevicesStyle.screenPadding)
                    .padding(.top, LinkedDevicesStyle.sectionGap)
                    .accessibilityIdentifier("linked-devices-notice")
            }
            if model.shouldOfferRetry {
                retryButton
            }
            if model.showsLoading {
                Text(LinkedDevicesPresenter.loadingText)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.progressFace, LinkedDevicesStyle.progressSize))
                    .foregroundStyle(LinkedDevicesStyle.progressForeground)
                    .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget, alignment: .leading)
                    .padding(.horizontal, LinkedDevicesStyle.screenPadding)
                    .accessibilityIdentifier("linked-devices-loading")
            }
            if let status = model.thisDeviceStatus {
                card(status)
            }
            if model.isUnlinkingThisDevice {
                // MSGR-32.8-IOS: the confirmed unlink's server call and erase are in flight.
                unlinkingLine
            }
            // MSGR-32.8-IOS: "Unlink this iPad" lives on this own-status screen, the one a linked iPad sees; drawn only
            // when the shell's account-mode gate installed the seam.
            LinkedDevicesThisDeviceRow(model: model)
                .padding(.horizontal, LinkedDevicesStyle.screenPadding)
            Text(LinkedDevicesPresenter.thisDeviceNote)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.detailFace, LinkedDevicesStyle.detailSize))
                .foregroundStyle(LinkedDevicesStyle.detailForeground)
                .padding(LinkedDevicesStyle.screenPadding)
                .accessibilityIdentifier("linked-devices-phone-note")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LinkedDevicesStyle.screenBackground.ignoresSafeArea())
        .task { await model.load() }
    }

    private var header: some View {
        LinkedDevicesHeaderBar(onBack: onBack)
    }

    private var retryButton: some View {
        LinkedDevicesRetryButton(model: model)
    }

    /// A spinner beside "Unlinking this iPad…" while the confirmed unlink runs.
    private var unlinkingLine: some View {
        HStack(spacing: LinkedDevicesStyle.sectionGap) {
            ProgressView()
                .tint(LinkedDevicesStyle.progressTint)
            Text(LinkedDevicesPresenter.unlinkingThisDeviceText)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.progressFace, LinkedDevicesStyle.progressSize))
                .foregroundStyle(LinkedDevicesStyle.progressForeground)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget, alignment: .leading)
        .padding(.horizontal, LinkedDevicesStyle.screenPadding)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("linked-devices-unlinking")
    }

    private func card(_ status: ThisDeviceStatus) -> some View {
        VStack(alignment: .leading, spacing: LinkedDevicesStyle.rowGap) {
            Text(LinkedDevicesPresenter.thisDeviceTitle)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.nameFace, LinkedDevicesStyle.nameSize))
                .foregroundStyle(LinkedDevicesStyle.nameForeground)
            switch status {
            case .linked:
                if let row = model.thisDeviceRow(now: now(), calendar: calendar, locale: locale) {
                    Text(row.name)
                        .font(LinkedDevicesStyle.font(LinkedDevicesStyle.detailFace, LinkedDevicesStyle.detailSize))
                        .foregroundStyle(LinkedDevicesStyle.detailForeground)
                    Text("\(row.linkedText) · \(row.lastActiveText)")
                        .font(LinkedDevicesStyle.font(LinkedDevicesStyle.detailFace, LinkedDevicesStyle.detailSize))
                        .foregroundStyle(LinkedDevicesStyle.detailForeground)
                }
            case .notListed:
                Text(LinkedDevicesPresenter.thisDeviceNotListedText)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.detailFace, LinkedDevicesStyle.detailSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
            }
        }
        .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.rowHeight, alignment: .leading)
        .padding(.horizontal, LinkedDevicesStyle.screenPadding)
        .padding(.top, LinkedDevicesStyle.sectionGap)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("linked-devices-this-device")
    }
}

/// The Linked devices header row (Back and the "Linked devices" title), shared by the phone's screen and a linked
/// device's own-status screen so the two never drift apart.
struct LinkedDevicesHeaderBar: View {
    let onBack: @MainActor () -> Void

    var body: some View {
        HStack(spacing: LinkedDevicesStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: LinkedDevicesStyle.backIconSize, height: LinkedDevicesStyle.backIconSize)
                    .foregroundStyle(LinkedDevicesStyle.headerForeground)
                    .frame(width: LinkedDevicesStyle.minHitTarget, height: LinkedDevicesStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to Privacy")
            .accessibilityIdentifier("linked-devices-back")
            Text(LinkedDevicesPresenter.title)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.titleFace, LinkedDevicesStyle.titleSize))
                .tracking(LinkedDevicesStyle.titleTracking)
                .foregroundStyle(LinkedDevicesStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-linked-devices")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LinkedDevicesStyle.headerInset)
        .frame(minHeight: LinkedDevicesStyle.headerHeight)
    }
}

/// "Try again" after a failed first load: the whole 44 pt pill is the tap area. Shared by both Linked devices screens.
struct LinkedDevicesRetryButton: View {
    let model: LinkedDevicesModel

    var body: some View {
        Button {
            Task { await model.load() }
        } label: {
            Text(LinkedDevicesPresenter.retryButton)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                .foregroundStyle(LinkedDevicesStyle.retryText)
                .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget)
                .msgrPressFill(
                    LinkedDevicesStyle.retryFill,
                    in: RoundedRectangle(cornerRadius: LinkedDevicesStyle.buttonCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .padding(.horizontal, LinkedDevicesStyle.screenPadding)
        .padding(.top, LinkedDevicesStyle.sectionGap)
        .accessibilityIdentifier("linked-devices-retry")
    }
}

/// MSGR-32.8-IOS: the "Unlink this iPad" row of the Linked devices screen and its confirmation. Drawn only when the
/// model holds the seam the shell installs for a linked iPad (its account-mode gate decides, never the width).
struct LinkedDevicesThisDeviceRow: View {
    @Bindable var model: LinkedDevicesModel

    var body: some View {
        if model.offersUnlinkThisDevice {
            Button {
                model.requestUnlinkThisDevice()
            } label: {
                Text(LinkedDevicesPresenter.unlinkThisDeviceRow)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
                    .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(model.isUnlinkingThisDevice)
            .accessibilityIdentifier("linked-devices-unlink-this-ipad")
            // On the row itself, so an iPad anchors the confirmation's popover to it.
            .modifier(LinkedDevicesThisDeviceDialog(model: model))
        }
    }
}

/// The confirmation `.confirmationDialog` of "Unlink this iPad": Unlink (destructive) and Cancel, which sends nothing.
struct LinkedDevicesThisDeviceDialog: ViewModifier {
    @Bindable var model: LinkedDevicesModel

    func body(content: Content) -> some View {
        content.confirmationDialog(
            LinkedDevicesPresenter.unlinkThisDeviceTitle,
            isPresented: $model.pendingUnlinkThisDevice,
            titleVisibility: .visible
        ) {
            Button(LinkedDevicesPresenter.unlinkThisDeviceConfirm, role: .destructive) {
                Task { await model.confirmUnlinkThisDevice() }
            }
            .accessibilityIdentifier("linked-devices-unlink-this-ipad-confirm")
            Button(LinkedDevicesPresenter.unlinkThisDeviceCancel, role: .cancel) {
                model.cancelUnlinkThisDevice()
            }
            .accessibilityIdentifier("msgr-alert-cancel")
        } message: {
            Text(LinkedDevicesPresenter.unlinkThisDeviceMessage)
        }
    }
}
