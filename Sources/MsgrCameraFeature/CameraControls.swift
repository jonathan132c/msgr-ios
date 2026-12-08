import MsgrDesign
import SwiftUI
#if os(iOS)
    import PhotosUI
#endif

/// The top row (design/msgr/Camera.dc.html, `top: 54px`): Close (44 pt) on the left, then Flash (glyph + word) and
/// Grid (44 pt) on the right, 8 pt apart, each on the translucent dark chip.
struct CameraTopRow: View {
    let model: CameraModel
    let onClose: @MainActor () -> Void

    var body: some View {
        HStack(spacing: CameraStyle.topGap) {
            Button(action: onClose) {
                CameraIcon(systemName: "xmark", size: CameraStyle.closeIconSize)
                    .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                    .cameraChip(chip)
            }
            .accessibilityLabel(CameraPresenter.closeLabel)
            .accessibilityIdentifier("camera-close")
            Spacer(minLength: 0)
            Button(action: model.cycleFlash) {
                HStack(spacing: CameraStyle.flashGap) {
                    CameraIcon(systemName: "bolt", size: CameraStyle.toolIconSize)
                    Text(CameraPresenter.flashWord(model.flash))
                        .font(CameraStyle.flashFont)
                        .frame(minWidth: CameraStyle.flashWordMinWidth, alignment: .leading)
                }
                .padding(.leading, CameraStyle.flashLeadingPadding)
                .padding(.trailing, CameraStyle.flashTrailingPadding)
                .frame(minWidth: CameraStyle.minHitTarget, minHeight: CameraStyle.buttonSize)
                .cameraChip(chip)
            }
            .accessibilityLabel(CameraPresenter.flashLabel(model.flash))
            .accessibilityHint(CameraPresenter.flashHint)
            .accessibilityIdentifier("camera-flash")
            Button(action: model.toggleGrid) {
                CameraIcon(systemName: "grid", size: CameraStyle.toolIconSize)
                    .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                    .cameraChip(chip)
            }
            .accessibilityLabel(CameraPresenter.gridLabel(showsGrid: model.showsGrid))
            .accessibilityAddTraits(model.showsGrid ? .isSelected : [])
            .accessibilityIdentifier("camera-grid")
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .foregroundStyle(CameraStyle.ink)
    }

    private var chip: RoundedRectangle {
        RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius)
    }
}

/// The status line (`role="status"`, 30 pt chip centred under the top row): the lock and "Nothing is saved until you
/// send" while idle. A failed capture says so here for `CameraModel.captureFailureDisplay`, without the lock — the
/// privacy cue is not drawn beside an error (MSGR-11.216-IOS).
///
/// SwiftUI has no live-region trait (`.updatesFrequently` alone announces nothing), so the line posts each change of
/// its text as a VoiceOver announcement (`CameraPresenter.statusAnnouncement`). While a clip records (MSGR-31.4-IOS)
/// it shows the pulsing red dot and the elapsed / limit timer ("00:07 / 01:00", plus "Recording without sound" without
/// the microphone); the timer is never read out every second — the model announces Recording started, "10 seconds
/// left" and Recording stopped itself.
struct CameraStatusLine: View {
    let model: CameraModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = CameraPresenter.status(captureFailed: model.captureFailed, video: model.failureWasRecording)
        HStack(spacing: CameraStyle.statusGap) {
            if model.isRecording {
                recording
            } else {
                if CameraPresenter.showsPrivacyLock(captureFailed: model.captureFailed) {
                    CameraIcon(systemName: "lock", size: CameraStyle.statusIconSize)
                }
                Text(text)
                    .font(CameraStyle.statusFont)
                    // Wraps at large Dynamic Type sizes instead of truncating the message.
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, CameraStyle.statusPadding)
        .frame(minHeight: CameraStyle.statusHeight)
        .background(CameraStyle.chipFill, in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .foregroundStyle(CameraStyle.ink)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("camera-status")
        .onChange(of: text) { previous, current in
            if let announcement = CameraPresenter.statusAnnouncement(from: previous, to: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }

    /// The dot (pulsing on one timeline, still under Reduce Motion) and the timer.
    @ViewBuilder private var recording: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            Circle()
                .fill(CameraStyle.recordingDot)
                .frame(width: CameraStyle.recordingDotSize, height: CameraStyle.recordingDotSize)
                .opacity(
                    CameraStyle.recordingDotOpacity(
                        at: context.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion
                    )
                )
        }
        .frame(width: CameraStyle.recordingDotSize, height: CameraStyle.recordingDotSize)
        .accessibilityHidden(true)
        Text(CameraPresenter.timerText(elapsed: model.recordingElapsed))
            .font(CameraStyle.timerFont)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        if model.recordsWithoutSound {
            Text(CameraPresenter.withoutSound)
                .font(CameraStyle.statusFont)
                // Wraps at large Dynamic Type sizes instead of truncating the notice, like the idle line.
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The zoom pills (`role="radiogroup"`): only the lenses the device has, the checked one white with dark ink. The
/// 36 × 32 pt pills sit the artboard's 4 pt apart inside its 4 pt padding; each one's 44 pt hit target is its 44 pt
/// row height plus a content shape reaching `zoomPillHitOutset` past each side, so it never widens the layout
/// (MSGR-11.216-IOS: a 44 pt layout frame put the drawn pills 8 pt apart).
struct CameraZoomPills: View {
    let model: CameraModel

    var body: some View {
        HStack(spacing: CameraStyle.zoomGap) {
            ForEach(model.pills, id: \.self) { pill in
                let selected = pill == model.selectedPill
                Button {
                    Task { await model.selectPill(pill) }
                } label: {
                    Text(pill.title)
                        .font(CameraStyle.zoomFont)
                        .foregroundStyle(CameraStyle.pillInk(selected: selected))
                        .padding(.horizontal, CameraStyle.zoomPillPadding)
                        .frame(minWidth: CameraStyle.zoomPillMinWidth, minHeight: CameraStyle.pillHeight)
                        .cameraPressFill(CameraStyle.pillFill(selected: selected), in: Capsule())
                        .frame(minHeight: CameraStyle.minHitTarget)
                        // The outset shape reaches 44 pt wide without taking layout width; like the mode pills' it
                        // also sets the accessibility frame CameraUITests' AC9 case measures.
                        .contentShape(Rectangle().inset(by: -CameraStyle.zoomPillHitOutset))
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityLabel(pill.accessibilityLabel)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(pill.identifier)
            }
        }
        .padding(.horizontal, CameraStyle.zoomPadding)
        .background(
            RoundedRectangle(cornerRadius: CameraStyle.zoomCornerRadius)
                .fill(CameraStyle.chipFill)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: CameraStyle.zoomCornerRadius))
                .padding(.vertical, CameraStyle.zoomChipVerticalInset)
        )
    }
}

/// The control area (`height: 188px`): the Photo / Video switch, then the photo picker, the shutter and Flip, then the
/// hint. `vertical` stacks the capture row top to bottom for the tablet's right-edge control area. `pickerOverride`
/// (MSGR-31.10-IOS, the Stories entry) replaces the system photo picker with the shell's action; nil keeps it.
struct CameraControlArea: View {
    let model: CameraModel
    let vertical: Bool
    var pickerOverride: (@MainActor () -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: CameraStyle.modeGap) {
                ForEach(CameraMode.allCases, id: \.self) { mode in
                    modePill(mode)
                }
            }
            .padding(.top, CameraStyle.modeTop)
            let row = vertical ? AnyLayout(VStackLayout(spacing: CameraStyle.captureRowTop))
                : AnyLayout(HStackLayout(spacing: 0))
            row {
                picker
                if !vertical {
                    Spacer(minLength: 0)
                }
                shutter
                if !vertical {
                    Spacer(minLength: 0)
                }
                flip
            }
            .padding(.horizontal, vertical ? 0 : CameraStyle.captureRowInset)
            .padding(.top, CameraStyle.captureRowTop)
            Text(CameraPresenter.hint(mode: model.mode, recording: model.isRecording, held: model.isRecordingHeld))
                .font(CameraStyle.hintFont)
                .foregroundStyle(CameraStyle.hint)
                .multilineTextAlignment(.center)
                .padding(.top, CameraStyle.hintTop)
                .accessibilityIdentifier("camera-hint")
            Spacer(minLength: 0)
        }
        .foregroundStyle(CameraStyle.ink)
    }

    private func modePill(_ mode: CameraMode) -> some View {
        let selected = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            Text(CameraPresenter.modeTitle(mode).uppercased())
                .font(CameraStyle.modeFont)
                .tracking(CameraStyle.modeTracking)
                .foregroundStyle(CameraStyle.pillInk(selected: selected))
                .padding(.horizontal, CameraStyle.modePadding)
                .frame(minHeight: CameraStyle.pillHeight)
                .cameraPressFill(CameraStyle.pillFill(selected: selected), in: Capsule())
                .frame(minWidth: CameraStyle.minHitTarget)
                // The 44 pt target reaches into the row's top / bottom padding without taking layout height; the
                // outset shape also sets the button's accessibility frame, which CameraUITests' AC9 case measures
                // at ≥ 44 pt.
                .contentShape(Rectangle().inset(by: -CameraStyle.pillHitOutset))
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(CameraPresenter.modeTitle(mode))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("camera-mode-\(mode.rawValue)")
    }

    private var shutter: some View {
        CameraShutter(model: model, enabled: capturesEnabled)
    }

    private var flip: some View {
        Button {
            Task { await model.flip() }
        } label: {
            CameraIcon(systemName: "arrow.triangle.2.circlepath", size: CameraStyle.flipIconSize)
                .frame(width: CameraStyle.flipSize, height: CameraStyle.flipSize)
                .cameraChip(Circle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!capturesEnabled)
        .opacity(capturesEnabled ? 1 : CameraStyle.disabledOpacity)
        .accessibilityLabel(CameraPresenter.flipLabel(position: model.position))
        .accessibilityIdentifier("camera-flip")
    }

    /// The shutter and Flip act only with camera access (MSGR-11.216-IOS: denied drew them live and silent).
    private var capturesEnabled: Bool {
        CameraStyle.capturesEnabled(permission: model.permission)
    }

    @ViewBuilder private var picker: some View {
        if let pickerOverride {
            pickerButton(action: pickerOverride)
        } else {
            #if os(iOS)
                CameraPhotoPicker(model: model)
            #else
                pickerButton {}
            #endif
        }
    }

    /// The picker tile as a plain button (same tile, label and identifier as the system picker's).
    private func pickerButton(action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { CameraPickerTile() }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(CameraPresenter.pickerLabel)
            .accessibilityIdentifier("camera-picker")
    }
}

/// A fixed-size glyph: the icons keep their size under Dynamic Type (the ticket), and are hidden from VoiceOver —
/// each button carries its own label.
struct CameraIcon: View {
    let systemName: String
    let size: CGFloat

    var body: some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The photo picker's tile (`52px`, a 2 pt 70 % white outline over the artboard's gradient).
struct CameraPickerTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: CameraStyle.pickerCornerRadius)
            .fill(CameraStyle.pickerFill)
            .overlay(
                RoundedRectangle(cornerRadius: CameraStyle.pickerCornerRadius)
                    .strokeBorder(CameraStyle.pickerBorder, lineWidth: CameraStyle.pickerBorderWidth)
            )
            .frame(width: CameraStyle.pickerSize, height: CameraStyle.pickerSize)
            .cameraPressFill(in: RoundedRectangle(cornerRadius: CameraStyle.pickerCornerRadius))
    }
}

#if os(iOS)
    /// Choose from your photos: the system's out-of-process PhotosPicker (images only). The picked photo's bytes go to
    /// review through `CameraModel.picked` — the picker grants read access to that one item, never the library.
    struct CameraPhotoPicker: View {
        let model: CameraModel
        @State private var item: PhotosPickerItem?

        var body: some View {
            PhotosPicker(selection: $item, matching: .images) {
                CameraPickerTile()
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityLabel(CameraPresenter.pickerLabel)
            .accessibilityIdentifier("camera-picker")
            .onChange(of: item) { _, picked in
                guard let picked else { return }
                item = nil
                Task {
                    if let data = try? await picked.loadTransferable(type: Data.self) {
                        await model.picked(data)
                    }
                }
            }
        }
    }
#endif
