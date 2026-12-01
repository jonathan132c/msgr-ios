import MsgrCore
import MsgrDesign
import SwiftUI

/// Secure-backup setup (MSGR-9.3-IOS), reached from Privacy's Secure backups row. Step 2 is laid out as
/// design/msgr/Backups.dc.html top to bottom: a 52 pt header (a 44 pt Back chevron, "Secure backups · step 2 of 3"
/// over the 24 pt "Save your recovery key"), the explanation, the surface card (Example key · 64 characters, Copy
/// recovery key and the 4 × 4 mono grid in alternating text / accent), Password manager and Print or write down, the
/// two tier cards, the acknowledgment and, at the bottom, Turn on backups over its footnote. Steps 1 and 3 and the done
/// state use the same header and roles. Every color, face and size comes from `BackupSetupStyle`; every string from
/// `BackupSetupPresenter`.
///
/// The whole flow is registered as the sensitive `.recoveryKey` screen, so it is hidden from screenshots and recordings
/// while Block screenshots is on; the share sheet is attached outside that container. Back drops the key (and the
/// model holding it is released with the pushed screen).
public struct BackupSetupView: View {
    @Bindable var model: BackupSetupModel
    let onBack: @MainActor () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: BackupSetupModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        screen
            .msgrSensitiveScreen(.recoveryKey)
            .onAppear { model.refreshConfiguration() }
            .onDisappear { model.cancelPendingExports() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    model.cancelPendingExports()
                }
            }
        #if os(iOS)
            .sheet(isPresented: $model.isSharing) {
                if let key = model.recoveryKey {
                    RecoveryKeyShareSheet(text: key.grouped).msgrSensitiveScreen(.recoveryKey)
                }
            }
        #endif
    }

    private var screen: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: BackupSetupStyle.screenGap) {
                        content
                    }
                    .padding(.horizontal, BackupSetupStyle.screenPadding)
                    .padding(.bottom, BackupSetupStyle.screenPadding)
                    // Short content keeps Turn on backups at the bottom as the artboard does; long content scrolls.
                    .frame(minHeight: proxy.size.height, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BackupSetupStyle.screenBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .explain:
            explainStep
        case .saveKey:
            saveKeyStep
        case .confirm:
            confirmStep
        case .done:
            doneStep
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: BackupSetupStyle.headerGap) {
            Button {
                if model.step == .confirm {
                    model.backToKey()
                } else {
                    model.discardKey()
                    onBack()
                }
            } label: {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: BackupSetupStyle.backIconSize, height: BackupSetupStyle.backIconSize)
                    .foregroundStyle(BackupSetupStyle.headerForeground)
                    .frame(width: BackupSetupStyle.minHitTarget, height: BackupSetupStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(model.step == .confirm ? "Back to recovery key" : BackupSetupPresenter.backLabel)
            .accessibilityIdentifier("backup-setup-back")
            VStack(alignment: .leading, spacing: 0) {
                Text(BackupSetupPresenter.stepLabel(model.step))
                    .font(BackupSetupStyle.font(BackupSetupStyle.stepFace, BackupSetupStyle.stepSize))
                    .foregroundStyle(BackupSetupStyle.stepForeground)
                    .accessibilityIdentifier("backup-setup-step")
                Text(BackupSetupPresenter.title(model.step))
                    .font(BackupSetupStyle.font(BackupSetupStyle.titleFace, BackupSetupStyle.titleSize))
                    .tracking(BackupSetupStyle.titleTracking)
                    .foregroundStyle(BackupSetupStyle.headerForeground)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("backup-setup-title")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BackupSetupStyle.headerInset)
        .frame(minHeight: BackupSetupStyle.headerHeight)
    }

    // MARK: Steps

    @ViewBuilder
    private var explainStep: some View {
        if model.turnedOff {
            bodyText(BackupSetupPresenter.turnedOffBody, id: "backup-turned-off")
        }
        bodyText(BackupSetupPresenter.explainBody, id: "backup-setup-explain")
        ForEach(Array(BackupSetupPresenter.explainPoints.enumerated()), id: \.offset) { offset, point in
            Text("\(offset + 1). \(point)")
                .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.bodySize))
                .foregroundStyle(BackupSetupStyle.strongForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        failureLine
        Spacer(minLength: 0)
        primaryButton(
            BackupSetupPresenter.continueLabel,
            enabled: true,
            id: "backup-setup-continue",
            action: model.beginSaveKey
        )
    }

    @ViewBuilder
    private var saveKeyStep: some View {
        bodyText(BackupSetupPresenter.keyExplanation, id: "backup-setup-explanation")
        if let key = model.recoveryKey {
            RecoveryKeyCard(key: key, onCopy: model.copyKey)
        }
        KeyActionButtons(onPasswordManager: model.shareToPasswordManager, onPrint: model.printKey)
        TierCards(selection: $model.tier)
        AcknowledgmentRow(isChecked: $model.acknowledged)
        failureLine
        Spacer(minLength: 0)
        VStack(spacing: BackupSetupStyle.footerGap) {
            primaryButton(
                BackupSetupPresenter.turnOnLabel,
                enabled: model.turnOnEnabled,
                id: "backup-setup-turn-on",
                action: model.continueToConfirmation
            )
            Text(BackupSetupPresenter.footnote)
                .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.footnoteSize))
                .foregroundStyle(BackupSetupStyle.footnoteForeground)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("backup-setup-footnote")
        }
    }

    @ViewBuilder
    private var confirmStep: some View {
        bodyText(BackupSetupPresenter.confirmBody, id: "backup-setup-confirm-explanation")
        ConfirmationFields(model: model)
        failureLine
        Spacer(minLength: 0)
        primaryButton(
            BackupSetupPresenter.confirmLabel,
            enabled: model.canSubmitConfirmation,
            id: "backup-setup-confirm"
        ) {
            Task { await model.confirm() }
        }
    }

    @ViewBuilder
    private var doneStep: some View {
        bodyText(BackupSetupPresenter.doneBody(for: model.configuredState), id: "backup-setup-done-body")
        if let tier = model.activeTier {
            bodyText(BackupSetupPresenter.activeTierLabel(tier), id: "backup-setup-active-tier")
        }
        if model.showsTierSelection {
            TierCards(selection: $model.tier).disabled(!model.canChangeTier)
            primaryButton(
                BackupSetupPresenter.applyTierLabel,
                enabled: model.canChangeTier,
                id: "backup-setup-apply-tier"
            ) { Task { await model.applyTierSelection() } }
        }
        failureLine
        if model.showsBackupNow, let backupNow = model.backupNow {
            BackupNowSection(model: backupNow).disabled(model.isWorking || model.backupOff?.isWorking == true)
        }
        if model.showsTurnOff, let backupOff = model.backupOff {
            // Turn off stays live during Back up now: it is how an in-progress run is cancelled (AC4).
            BackupOffSection(model: backupOff).disabled(model.isWorking)
        }
        Spacer(minLength: 0)
        primaryButton(BackupSetupPresenter.doneLabel, enabled: true, id: "backup-setup-done", action: onBack)
    }

    // MARK: Pieces

    private func bodyText(_ text: String, id: String) -> some View {
        Text(text)
            .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.bodySize))
            .foregroundStyle(BackupSetupStyle.bodyForeground)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var failureLine: some View {
        if let failure = model.failure {
            Text(failure.message)
                .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.footnoteSize))
                .foregroundStyle(BackupSetupStyle.failureForeground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("backup-setup-failure")
        }
    }

    private func primaryButton(
        _ title: String,
        enabled: Bool,
        id: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(BackupSetupStyle.font(BackupSetupStyle.primaryFace, BackupSetupStyle.primarySize))
                .foregroundStyle(BackupSetupStyle.primaryForeground(enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.primaryHeight)
                .msgrPressFill(
                    BackupSetupStyle.primaryFill(enabled: enabled),
                    in: RoundedRectangle(cornerRadius: BackupSetupStyle.primaryCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }
}
