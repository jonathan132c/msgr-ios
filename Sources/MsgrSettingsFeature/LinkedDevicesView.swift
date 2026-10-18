import Foundation
import MsgrDesign
import SwiftUI

/// The Linked devices screen (MSGR-7.3-IOS), reached from Privacy's Linked devices row: a 52 pt header (Back and the
/// "Linked devices" title) with "N of 5" beneath it, the linked devices (this phone is counted, not listed) — each row
/// its name, Linked <date> and Last active <relative>, swiped to Unlink after a confirmation — and Link new device,
/// which opens the camera scanner (iOS only) and is disabled with "You've reached the limit of 5 devices" at 5.
/// Every visual value comes from `LinkedDevicesStyle`, every string from `LinkedDevicesPresenter` and the model.
/// The scanner is registered as the sensitive `.deviceLinking` screen.
public struct LinkedDevicesView: View {
    @Bindable private var model: LinkedDevicesModel
    private let onBack: @MainActor () -> Void
    private let now: () -> Date
    private let calendar: Calendar
    private let locale: Locale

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
        VStack(alignment: .leading, spacing: 0) {
            header
            if let notice = model.notice {
                noticeLine(notice)
            }
            list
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
        } message: { _ in
            Text("It will stop receiving your messages.")
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $model.isScanning) {
            LinkingScannerView(
                onScan: { text in Task { await model.scanned(text) } },
                onCancel: { model.isScanning = false }
            )
            .msgrSensitiveScreen(.deviceLinking)
        }
        #endif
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
                .buttonStyle(.plain)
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

    private var list: some View {
        List {
            ForEach(LinkedDevicesPresenter.rows(model.devices, now: now(), calendar: calendar, locale: locale)) { row in
                LinkedDeviceRowView(row: row)
                    .listRowBackground(LinkedDevicesStyle.rowBackground)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Unlink") { model.requestUnlink(deviceId: row.id) }
                            .tint(LinkedDevicesStyle.unlinkTint)
                            .accessibilityIdentifier("linked-device-unlink-\(row.id)")
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("linked-devices-list")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: LinkedDevicesStyle.sectionGap) {
            if let limit = model.limitMessage, model.notice != .limitReached {
                Text(limit)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.noticeFace, LinkedDevicesStyle.noticeSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
                    .accessibilityIdentifier("linked-devices-limit")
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
                    .background(
                        model.canLinkNewDevice ? LinkedDevicesStyle.buttonFill : LinkedDevicesStyle.disabledFill,
                        in: RoundedRectangle(cornerRadius: LinkedDevicesStyle.buttonCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canLinkNewDevice)
            .accessibilityIdentifier("linked-devices-link")
        }
        .padding(LinkedDevicesStyle.screenPadding)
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
