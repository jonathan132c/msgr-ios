import MsgrDesign
import SwiftUI

/// Turn off's copy (MSGR-9.7-IOS). The consequence is the design of record's own sentence
/// (design/msgr/Backups.dc.html: "Turning backups off deletes the stored copy."). Static per case: never a server
/// answer, and a failure never says the backup was deleted when it was not.
public extension BackupSetupPresenter {
    static let turnOffLabel = "Turn off backups"
    static let turningOffLabel = "Turning off…"
    static let turnOffConfirmTitle = "Turn off backups?"
    static let turnOffConfirmMessage =
        "Turning backups off deletes the stored copy. It can't be recovered, and this phone stops backing up."
    static let turnOffConfirmAction = "Turn off and delete"
    static let turnOffCancel = "Cancel"
    static let turnedOffBody = "Backups are off. The stored copy was deleted."

    static func turnOffFailure(_ error: BackupOffError) -> String {
        switch error {
        case .notDeleted:
            "Couldn't delete your stored backup, so backups are still on. Check your connection and try again."
        case .cleanupIncomplete:
            "Your stored backup was deleted, but this phone couldn't finish turning backups off. Try again."
        }
    }
}

/// Turn off on the configured Secure backups screen (MSGR-9.7-IOS). The artboard draws no Turn off control, so this
/// reuses its key-action button role (surface2, 48 pt, semibold) in the warn color the setup uses for consequences,
/// and a confirmation naming the consequence. Every value comes from `BackupSetupStyle`, every string from
/// `BackupSetupPresenter`.
struct BackupOffSection: View {
    @Bindable var model: BackupOffModel

    var body: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.screenGap) {
            if let failure = model.failure {
                Text(BackupSetupPresenter.turnOffFailure(failure))
                    .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.footnoteSize))
                    .foregroundStyle(BackupSetupStyle.failureForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("backup-turn-off-failure")
            }
            Button(action: model.requestTurnOff) {
                Text(model.isWorking ? BackupSetupPresenter.turningOffLabel : BackupSetupPresenter.turnOffLabel)
                    .font(BackupSetupStyle.font(BackupSetupStyle.turnOffFace, BackupSetupStyle.bodySize))
                    .foregroundStyle(BackupSetupStyle.turnOffForeground)
                    .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.turnOffHeight)
                    .msgrPressFill(
                        BackupSetupStyle.turnOffFill,
                        in: RoundedRectangle(cornerRadius: BackupSetupStyle.actionCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(model.isWorking)
            .accessibilityIdentifier("backup-turn-off")
        }
        .alert(BackupSetupPresenter.turnOffConfirmTitle, isPresented: $model.isConfirming) {
            Button(BackupSetupPresenter.turnOffConfirmAction, role: .destructive) {
                Task { await model.confirmTurnOff() }
            }
            .accessibilityIdentifier("msgr-alert-backup-delete")
            Button(BackupSetupPresenter.turnOffCancel, role: .cancel) { model.cancelTurnOff() }
                .accessibilityIdentifier("msgr-alert-backup-cancel")
        } message: {
            Text(BackupSetupPresenter.turnOffConfirmMessage)
        }
    }
}
