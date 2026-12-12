import Foundation
import MsgrDesign
import SwiftUI

/// The Linked devices screen (MSGR-7.3-IOS), reached from Privacy's Linked devices row: a 52 pt header (Back and the
/// "Linked devices" title) with "N of 5" beneath it, the linked devices (this phone is counted, not listed) — each row
/// its name, Linked <date> and Last active <relative>, swiped to Unlink after a confirmation — and Link new device,
/// which opens the camera scanner (iOS only) and is disabled with "You've reached the limit of 5 devices" at 5.
/// A scanned code links only after "Link this device?" is accepted. The first load shows a loading row and, when it
/// failed, "Try again"; an account with only this phone shows an empty state; a link's wait shows its progress
/// (MSGR-11.37-IOS). Every visual value comes from `LinkedDevicesStyle`, every string from `LinkedDevicesPresenter` and
/// the model.
/// The scanner is registered as the sensitive `.deviceLinking` screen.
public struct LinkedDevicesView: View {
    @Bindable private var model: LinkedDevicesModel
    private let onBack: @MainActor () -> Void
    private let now: () -> Date
    private let calendar: Calendar
    private let locale: Locale
    @State private var revealedDeviceID: Int?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `now`, `calendar` and `locale` format the rows' dates (injected so previews and tests read fixed text).
    public init(
        model: LinkedDevicesModel,
        onBack: @escaping @MainActor () -> Void,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        self.model = model
        self.onBack = onBack
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    public var body: some View {
        if model.isThisDeviceScope {
            // MSGR-32.15-IOS: a linked device sees only its own status (LinkedDevicesView+ThisDevice.swift).
            LinkedDevicesThisDeviceView(model: model, onBack: onBack, now: now, calendar: calendar, locale: locale)
        } else {
            accountBody
        }
    }

    private var accountBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let notice = model.notice {
                noticeLine(notice)
            }
            if model.shouldOfferRetry {
                retryButton
            }
            if model.showsLoading {
                progressLine(LinkedDevicesPresenter.loadingText, id: "linked-devices-loading")
            }
            if model.showsEmptyState {
                emptyState
            } else {
                list
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LinkedDevicesStyle.screenBackground.ignoresSafeArea())
        .task { await model.load() }
        .confirmationDialog(
            unlinkTitle,
            isPresented: unlinkPresented,
            titleVisibility: .visible,
            presenting: model.pendingUnlink
        ) { device in
            // The dialog's dismissal clears `pendingUnlink` before this task runs, so the device travels with it.
            Button("Unlink", role: .destructive) {
                Task { await model.confirmUnlink(device) }
            }
            .accessibilityIdentifier("linked-devices-unlink-confirm")
            Button("Cancel", role: .cancel) { model.cancelUnlink() }
                .accessibilityIdentifier("msgr-alert-cancel")
        } message: { _ in
            Text("It will stop receiving your messages.")
        }
        .confirmationDialog(
            LinkedDevicesPresenter.linkConfirmTitle,
            isPresented: linkPresented,
            titleVisibility: .visible,
            presenting: model.pendingLink
        ) { payload in
            // The dismissal clears `pendingLink` before this task runs, so the payload travels with it.
            Button(LinkedDevicesPresenter.linkConfirmButton) {
                Task { await model.confirmLink(payload) }
            }
            .accessibilityIdentifier("linked-devices-link-confirm")
            Button(LinkedDevicesPresenter.linkCancelButton, role: .cancel) { model.cancelLink() }
                .accessibilityIdentifier("linked-devices-link-cancel")
        } message: { _ in
            Text(LinkedDevicesPresenter.linkConfirmMessage)
        }
        .modifier(LinkedDevicesHistoryDecision(model: model))
        #if os(iOS)
            .fullScreenCover(isPresented: $model.isScanning) {
                LinkingScannerView(
                    onScan: { text in model.scanned(text) },
                    onCancel: { model.isScanning = false }
                )
                .msgrSensitiveScreen(.deviceLinking)
            }
        #endif
    }

    private var linkPresented: Binding<Bool> {
        let model = model
        return Binding(
            get: { model.pendingLink != nil },
            set: { isPresented in
                if !isPresented {
                    model.cancelLink()
                }
            }
        )
    }

    private var unlinkTitle: String {
        model.pendingUnlink.map { "Unlink \(LinkedDevicesPresenter.displayName($0))?" } ?? "Unlink device?"
    }

    private var unlinkPresented: Binding<Bool> {
        let model = model
        return Binding(
            get: { model.pendingUnlink != nil },
            set: { isPresented in
                if !isPresented {
                    model.cancelUnlink()
                }
            }
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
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
            if model.hasLoaded {
                Text(LinkedDevicesPresenter.countText(model.count))
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.countFace, LinkedDevicesStyle.countSize))
                    .foregroundStyle(LinkedDevicesStyle.countForeground)
                    .padding(.horizontal, LinkedDevicesStyle.screenPadding)
                    .accessibilityIdentifier("linked-devices-count")
            }
        }
    }

    private func noticeLine(_ notice: LinkedDevicesModel.Notice) -> some View {
        Text(notice.message)
            .font(LinkedDevicesStyle.font(LinkedDevicesStyle.noticeFace, LinkedDevicesStyle.noticeSize))
            .foregroundStyle(
                notice.isSuccess ? LinkedDevicesStyle.successForeground : LinkedDevicesStyle.failureForeground
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LinkedDevicesStyle.screenPadding)
            .padding(.top, LinkedDevicesStyle.sectionGap)
            .accessibilityIdentifier("linked-devices-notice")
    }

    /// "Try again" after a failed first load: the whole 44 pt pill is the tap area.
    private var retryButton: some View {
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

    /// A spinner beside static status copy (the first load, or a link waiting for the other device).
    private func progressLine(
        _ text: String,
        id: String,
        inset: CGFloat = LinkedDevicesStyle.screenPadding
    ) -> some View {
        HStack(spacing: LinkedDevicesStyle.sectionGap) {
            ProgressView()
                .tint(LinkedDevicesStyle.progressTint)
            Text(text)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.progressFace, LinkedDevicesStyle.progressSize))
                .foregroundStyle(LinkedDevicesStyle.progressForeground)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget, alignment: .leading)
        .padding(.horizontal, inset)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: LinkedDevicesStyle.sectionGap) {
            if let limit = model.limitMessage, model.notice != .limitReached {
                Text(limit)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.noticeFace, LinkedDevicesStyle.noticeSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
                    .accessibilityIdentifier("linked-devices-limit")
            }
            if model.isLinking {
                // The footer is already inset by the screen padding.
                progressLine(LinkedDevicesPresenter.linkingText, id: "linked-devices-linking", inset: 0)
            }
            if model.isTransferringHistory {
                progressLine(LinkedDevicesPresenter.historyTransferringText, id: "linked-devices-history", inset: 0)
            }
            Button {
                model.beginScanning()
            } label: {
                Text(LinkedDevicesPresenter.linkButton)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                    .foregroundStyle(
                        model.canLinkNewDevice ? LinkedDevicesStyle.buttonText : LinkedDevicesStyle.disabledText
                    )
                    .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.buttonHeight)
                    .msgrPressFill(
                        LinkedDevicesStyle.buttonBackground(isEnabled: model.canLinkNewDevice),
                        in: RoundedRectangle(cornerRadius: LinkedDevicesStyle.buttonCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(!model.canLinkNewDevice)
            .accessibilityIdentifier("linked-devices-link")
        }
        .padding(LinkedDevicesStyle.screenPadding)
    }
}

/// The list area (moved out of the struct body to keep it within SwiftLint's type-body length).
private extension LinkedDevicesView {
    /// What the list area says when this phone is the account's only device.
    var emptyState: some View {
        Text(LinkedDevicesPresenter.emptyText)
            .font(LinkedDevicesStyle.font(LinkedDevicesStyle.emptyFace, LinkedDevicesStyle.emptySize))
            .foregroundStyle(LinkedDevicesStyle.emptyForeground)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(LinkedDevicesStyle.screenPadding)
            .accessibilityIdentifier("linked-devices-empty")
    }

    var list: some View {
        List {
            ForEach(LinkedDevicesPresenter.rows(model.devices, now: now(), calendar: calendar, locale: locale)) { row in
                SwipeableLinkedDeviceRow(
                    row: row,
                    revealedDeviceID: $revealedDeviceID,
                    onUnlink: { model.requestUnlink(deviceId: row.id) }
                )
                .listRowBackground(LinkedDevicesStyle.rowBackground)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("linked-devices-list")
    }
}

/// One linked device: its name over "Linked <date> · Last active <relative>", one accessibility element.
struct LinkedDeviceRowView: View {
    let row: LinkedDeviceRow

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: LinkedDevicesStyle.rowGap) {
            Text(row.name)
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.nameFace, LinkedDevicesStyle.nameSize))
                .foregroundStyle(LinkedDevicesStyle.nameForeground)
            Text("\(row.linkedText) · \(row.lastActiveText)")
                .font(LinkedDevicesStyle.font(LinkedDevicesStyle.detailFace, LinkedDevicesStyle.detailSize))
                .foregroundStyle(LinkedDevicesStyle.detailForeground)
        }
        .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }
}
