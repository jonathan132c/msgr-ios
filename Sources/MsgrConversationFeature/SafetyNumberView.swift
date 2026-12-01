import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI

/// The Verify safety number screen (MSGR-2.7-IOS), pushed from the contact profile (MSGR-18.2-IOS): a back chevron
/// (labelled with the screen it returns to) and the title,
/// the 60 digits as 12 groups of 5 in JetBrains Mono (4 groups per line, or 3/2/1 when 4 do not fit at large Dynamic
/// Type), the QR code of our scannable fingerprint, Scan code (the camera, iOS only), the match / mismatch banner and
/// the Mark as verified toggle. Every value comes from `SafetyNumberStyle` and `SafetyNumberPresenter`. A scan's match
/// / mismatch result is also announced to VoiceOver (`SafetyNumberPresenter.scanAnnouncement`). Registered as the
/// sensitive `.conversation` screen, like the conversation it belongs to.
public struct SafetyNumberView: View {
    @Bindable private var model: SafetyNumberModel
    private let onBack: @MainActor () -> Void
    /// The Back control's label: the screen its Back returns to ("Back to conversation", or "Back to contact profile"
    /// when the contact profile pushed it).
    private let backLabel: String
    @State private var isScanning = false

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        model: SafetyNumberModel,
        backLabel: String = TimerPresenter.backToConversation,
        onBack: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.backLabel = backLabel
        self.onBack = onBack
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: SafetyNumberStyle.sectionGap) {
                    content
                }
                .padding(.horizontal, SafetyNumberStyle.screenPadding)
                .padding(.vertical, SafetyNumberStyle.sectionGap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(SafetyNumberStyle.screenBackground.ignoresSafeArea())
        .onChange(of: model.scanResult) { previous, current in
            if let announcement = SafetyNumberPresenter.scanAnnouncement(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        .msgrSensitiveScreen(.conversation)
        .task { await model.load() }
        #if os(iOS)
            .fullScreenCover(isPresented: $isScanning) {
                QRScannerView(
                    onScan: { text in
                        isScanning = false
                        Task { await model.scanned(text: text) }
                    },
                    onCancel: { isScanning = false }
                )
            }
        #endif
    }

    private var header: some View {
        HStack(spacing: SafetyNumberStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: SafetyNumberStyle.iconSize, height: SafetyNumberStyle.iconSize)
                    .foregroundStyle(SafetyNumberStyle.headerForeground)
                    .frame(width: SafetyNumberStyle.minHitTarget, height: SafetyNumberStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(backLabel)
            .accessibilityIdentifier("safety-number-back")
            Text(SafetyNumberPresenter.title)
                .font(SafetyNumberStyle.titleFont)
                .foregroundStyle(SafetyNumberStyle.headerForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("safety-number-title")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SafetyNumberStyle.headerInset)
        .frame(minHeight: SafetyNumberStyle.headerHeight)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .tint(SafetyNumberStyle.progressTint)
        case .unavailable:
            caption(SafetyNumberPresenter.unavailableText, identifier: "safety-number-unavailable")
        case .failed:
            caption(SafetyNumberPresenter.failedText, identifier: "safety-number-failed")
        case .ready:
            ready
        }
    }

    @ViewBuilder
    private var ready: some View {
        qrCode
        digits
        caption(model.explanation, identifier: "safety-number-explanation")
        if let note = model.nicknameNote {
            caption(note, identifier: "safety-number-nickname-note")
        }
        if let result = model.scanResult {
            scanBanner(result)
        }
        scanButton
        verifiedToggle
        caption(model.verifiedFootnote, identifier: "safety-number-verified-footnote")
        if model.writeFailed {
            caption(SafetyNumberPresenter.writeFailedText, identifier: "safety-number-write-failed")
        }
    }

    @ViewBuilder
    private var qrCode: some View {
        if let image = SafetyNumberQRCode.image(for: model.qrPayload) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: SafetyNumberStyle.qrSize, height: SafetyNumberStyle.qrSize)
                .padding(SafetyNumberStyle.tilePadding)
                .background(
                    SafetyNumberStyle.qrBackground,
                    in: RoundedRectangle(cornerRadius: SafetyNumberStyle.tileCornerRadius, style: .continuous)
                )
                .accessibilityElement()
                .accessibilityLabel("Safety number QR code")
                .accessibilityIdentifier("safety-number-qr")
        }
    }

    /// The first of `SafetyNumberPresenter.lineWidths` whose grid fits the tile's width; a group never wraps or
    /// truncates mid-group. `ViewThatFits` renders only the chosen grid, so there are always 12 group elements.
    private var digits: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(SafetyNumberPresenter.lineWidths, id: \.self) { perLine in
                grid(perLine: perLine)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(SafetyNumberStyle.tilePadding)
        .background(
            SafetyNumberStyle.tileFill,
            in: RoundedRectangle(cornerRadius: SafetyNumberStyle.tileCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SafetyNumberPresenter.accessibilityLabel(model.groups))
        .accessibilityIdentifier("safety-number-digits")
    }

    private func grid(perLine: Int) -> some View {
        let lines = SafetyNumberPresenter.lines(model.groups, perLine: perLine)
        return VStack(spacing: SafetyNumberStyle.lineGap) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: SafetyNumberStyle.groupGap) {
                    ForEach(Array(line.enumerated()), id: \.offset) { _, group in
                        Text(group)
                            .font(SafetyNumberStyle.digitFont)
                            .foregroundStyle(SafetyNumberStyle.digits)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityIdentifier("safety-number-group")
                    }
                }
            }
        }
    }

    private func scanBanner(_ result: SafetyNumberComparison) -> some View {
        let matched = result == .match
        return HStack(spacing: SafetyNumberStyle.headerGap) {
            Image(systemName: matched ? "checkmark.shield" : "exclamationmark.shield")
                .accessibilityHidden(true)
            Text(matched ? SafetyNumberPresenter.matchText : SafetyNumberPresenter.mismatchText)
                .font(SafetyNumberStyle.captionFont)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(matched ? SafetyNumberStyle.matchForeground : SafetyNumberStyle.mismatchForeground)
        .padding(SafetyNumberStyle.bannerPadding)
        .background(
            matched ? AnyShapeStyle(SafetyNumberStyle.matchFill) : AnyShapeStyle(SafetyNumberStyle.mismatchFill),
            in: RoundedRectangle(cornerRadius: SafetyNumberStyle.bannerCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(matched ? "safety-number-match" : "safety-number-mismatch")
    }

    private var scanButton: some View {
        Button {
            model.clearScanResult()
            isScanning = true
        } label: {
            Label(SafetyNumberPresenter.scanTitle, systemImage: "qrcode.viewfinder")
                .font(SafetyNumberStyle.labelFont)
                .foregroundStyle(SafetyNumberStyle.actionForeground)
                .frame(maxWidth: .infinity, minHeight: SafetyNumberStyle.minHitTarget)
                .msgrPressFill(
                    SafetyNumberStyle.actionFill,
                    in: RoundedRectangle(cornerRadius: SafetyNumberStyle.actionCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("safety-number-scan")
    }

    private var verifiedToggle: some View {
        Toggle(isOn: Binding(
            get: { model.isVerified },
            set: { verified in Task { await model.setVerified(verified) } }
        )) {
            HStack(spacing: SafetyNumberStyle.headerGap) {
                Text(SafetyNumberPresenter.markVerifiedTitle)
                    .font(SafetyNumberStyle.labelFont)
                    .foregroundStyle(SafetyNumberStyle.labelForeground)
                if model.isVerified {
                    Image(systemName: "checkmark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: SafetyNumberStyle.verifiedIconSize, height: SafetyNumberStyle.verifiedIconSize)
                        .foregroundStyle(SafetyNumberStyle.verified)
                        .accessibilityHidden(true)
                }
            }
        }
        .toggleStyle(SafetyNumberStyle.toggleStyle)
        .frame(minHeight: SafetyNumberStyle.minHitTarget)
        .accessibilityIdentifier("safety-number-mark-verified")
    }

    private func caption(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(SafetyNumberStyle.captionFont)
            .foregroundStyle(SafetyNumberStyle.explanation)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(identifier)
    }
}
