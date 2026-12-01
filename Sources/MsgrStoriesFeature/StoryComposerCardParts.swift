import MsgrDesign
import SwiftUI

private typealias Style = StoryComposerStyle
private typealias Metric = MsgrStoryComposerMetric

/// The composer's card chrome, shared by the Send to card and the New custom list editor's cards (MSGR-11.176-IOS, so
/// the two screens can never drift apart): the 13 pt uppercase header, a 1 pt line, then `content`, on `surface` at
/// the card radius.
struct StoryComposerCard<Content: View>: View {
    let title: String
    var headerIdentifier: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            StoryComposerSeparator()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.surface, in: RoundedRectangle(cornerRadius: Metric.cardRadius))
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius))
        .padding(.horizontal, Metric.canvasSideMargin)
        .padding(.top, Metric.cardTop)
    }

    @ViewBuilder private var header: some View {
        let text = Text(title.uppercased())
            .font(Style.cardHeaderFont).tracking(Metric.cardHeaderTracking)
            .foregroundStyle(Style.muted)
            .padding(.horizontal, Metric.cardPadding)
            .padding(.top, Metric.cardHeaderTop).padding(.bottom, Metric.cardHeaderBottom)
            .accessibilityAddTraits(.isHeader)
        if let headerIdentifier {
            text.accessibilityIdentifier(headerIdentifier)
        } else {
            text
        }
    }
}

/// The 1 pt line between a card's rows (the artboard's `border-top`), hidden from VoiceOver.
struct StoryComposerSeparator: View {
    var body: some View {
        Rectangle().fill(Style.line).frame(height: Metric.separator).accessibilityHidden(true)
    }
}

/// One radio row of a card, shared by the Send to card's audience rows and the list editor's person rows
/// (MSGR-11.176-IOS): a plain `Button` running `action`, the ring, `label`, then a spacer, at the row's padding and
/// ≥ 44 pt height, the whole row tappable and read by VoiceOver as one button, selected while `selected`. Callers add
/// their own accessibility label and identifier.
struct StoryComposerRadioRow<Label: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metric.rowGap) {
                StoryComposerRadio(selected: selected)
                label()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metric.cardPadding)
            .frame(minHeight: Metric.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The 20 pt selection ring of a card row: `lineStrong` when not selected, `accent` with the centre dot when selected.
struct StoryComposerRadio: View {
    let selected: Bool

    var body: some View {
        Circle()
            .strokeBorder(selected ? Style.accent : Style.lineStrong, lineWidth: Metric.radioBorder)
            .frame(width: Metric.radioSize, height: Metric.radioSize)
            .overlay {
                if selected {
                    Circle().fill(Style.accentFill).frame(width: Metric.radioDot, height: Metric.radioDot)
                }
            }
    }
}
