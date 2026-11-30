import SwiftUI

/// The verified safety-number seal from Main.dc.html, in its original 24-unit coordinate space.
public struct MsgrVerifiedBadge: View {
    public static let avatarDiameter: CGFloat = 18
    public static let avatarOverhang: CGFloat = 5

    public init() {}

    public var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / 24
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            let seal = Self.seal.applying(transform)
            ZStack {
                seal.stroke(MsgrColor.background, lineWidth: 3 * scale)
                seal.fill(MsgrColor.accentFade)
                Self.check.applying(transform)
                    .stroke(MsgrColor.onAccent, style: StrokeStyle(
                        lineWidth: 2.4 * scale,
                        lineCap: .round,
                        lineJoin: .round
                    ))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Verified")
        .allowsHitTesting(false)
    }

    private static let seal: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 10.49, y: 1.74))
        func curve(_ cx: CGFloat, _ cy: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
        }
        curve(12, 0.80, 13.51, 1.74)
        curve(15.03, 2.68, 16.81, 2.81)
        curve(18.58, 2.94, 19.26, 4.59)
        curve(19.93, 6.24, 21.29, 7.39)
        curve(22.65, 8.54, 22.23, 10.27)
        curve(21.80, 12, 22.23, 13.73)
        curve(22.65, 15.46, 21.29, 16.61)
        curve(19.93, 17.76, 19.26, 19.41)
        curve(18.58, 21.06, 16.81, 21.19)
        curve(15.03, 21.32, 13.51, 22.26)
        curve(12, 23.20, 10.49, 22.26)
        curve(8.97, 21.32, 7.19, 21.19)
        curve(5.42, 21.06, 4.74, 19.41)
        curve(4.07, 17.76, 2.71, 16.61)
        curve(1.35, 15.46, 1.77, 13.73)
        curve(2.20, 12, 1.77, 10.27)
        curve(1.35, 8.54, 2.71, 7.39)
        curve(4.07, 6.24, 4.74, 4.59)
        curve(5.42, 2.94, 7.19, 2.81)
        curve(8.97, 2.68, 10.49, 1.74)
        path.closeSubpath()
        return path
    }()

    private static let check: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 7.6, y: 12.3))
        path.addLine(to: CGPoint(x: 10.6, y: 15.3))
        path.addLine(to: CGPoint(x: 16.4, y: 9.1))
        return path
    }()

    /// Measures a single line of the adjacent text in its actual font, including Dynamic Type.
    public static func besideName(font: Font) -> some View {
        LineHeightSquare {
            Text(verbatim: "Ag").font(font).hidden().accessibilityHidden(true)
            MsgrVerifiedBadge()
        }
    }
}

private struct LineHeightSquare: Layout {
    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let side = subviews[0].sizeThatFits(.unspecified).height
        return CGSize(width: side, height: side)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

public extension View {
    func msgrVerifiedAvatar(_ verified: Bool, identifier: String = "verified-avatar") -> some View {
        overlay(alignment: .bottomTrailing) {
            if verified {
                MsgrVerifiedBadge()
                    .frame(width: MsgrVerifiedBadge.avatarDiameter, height: MsgrVerifiedBadge.avatarDiameter)
                    .padding([.trailing, .bottom], -MsgrVerifiedBadge.avatarOverhang)
                    .accessibilityIdentifier(identifier)
                    .accessibilityHidden(true)
            }
        }
    }
}
