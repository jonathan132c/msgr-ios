import MsgrDesign
import SwiftUI

/// A Linked devices row swiped to reveal Unlink (MSGR-27.1-IOS replaces the system swipe action so Unlink takes the
/// shared press feedback). Like the system action, a vertical drag, a scroll of the list or a tap on a row body closes
/// a revealed Unlink.
struct SwipeableLinkedDeviceRow: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var unlinkWidth: CGFloat = 0
    @GestureState private var dragWidth: CGFloat = 0

    let row: LinkedDeviceRow
    @Binding var revealedDeviceID: Int?
    let onUnlink: () -> Void

    var body: some View {
        let isRevealed = revealedDeviceID == row.id
        let leading: CGFloat = layoutDirection == .rightToLeft ? 1 : -1
        let reveal = min(unlinkWidth, max(0, (isRevealed ? unlinkWidth : 0) + leading * dragWidth))
        // The row keeps its original text layout. The overlay receives the row's actual height.
        LinkedDeviceRowView(row: row)
            .fixedSize(horizontal: false, vertical: true)
        #if DEBUG
            .modifier(DeviceSwipeProbe(rowID: row.id, isDragging: dragWidth != 0, actionWidth: unlinkWidth))
        #endif
            // SwiftUI mirrors drawing offsets in RTL. The gesture translation above uses screen coordinates.
            .offset(x: -reveal)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .updating($dragWidth) { value, width, _ in
                        let delta = value.translation
                        if abs(delta.width) > abs(delta.height) {
                            width = delta.width
                        }
                    }
                    .onEnded { value in
                        let delta = value.translation
                        guard abs(delta.width) > abs(delta.height) else {
                            closeRevealed()
                            return
                        }
                        withAnimation(.default) {
                            revealedDeviceID = leading * delta.width > 0 ? row.id : nil
                        }
                    }
            )
            // Like the system swipe action: a tap on any row body closes a revealed Unlink.
            .gesture(TapGesture().onEnded(closeRevealed), including: revealedDeviceID == nil ? .subviews : .all)
            // Scrolling the list moves the revealed row, which closes its Unlink.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { _ in
                if isRevealed {
                    closeRevealed()
                }
            }
            .accessibilityAction(named: Text("Unlink"), requestUnlink)
            .overlay(alignment: .trailing) {
                unlinkLabel.hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { unlinkWidth = $0 }
                    .overlay(alignment: .trailing) {
                        if reveal > 0 {
                            unlinkButton(width: reveal)
                                .allowsHitTesting(isRevealed)
                        }
                    }
            }
        #if DEBUG
            .coordinateSpace(name: row.id)
        #endif
    }

    private func unlinkButton(width: CGFloat) -> some View {
        Button(action: requestUnlink) {
            unlinkLabel
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: width, alignment: .leading)
                .clipped()
                .msgrPressFill(
                    LinkedDevicesStyle.unlinkTint,
                    in: Rectangle(),
                    traceID: "linked-device-unlink-\(row.id)"
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("linked-device-unlink-\(row.id)")
    }

    private var unlinkLabel: some View {
        Text("Unlink")
            .font(LinkedDevicesStyle.font(LinkedDevicesStyle.unlinkFace, LinkedDevicesStyle.unlinkSize))
            .foregroundStyle(LinkedDevicesStyle.unlinkText)
            .padding(.horizontal, LinkedDevicesStyle.screenPadding)
            .frame(minWidth: LinkedDevicesStyle.minHitTarget, maxHeight: .infinity)
    }

    private func closeRevealed() {
        guard revealedDeviceID != nil else { return }
        withAnimation(.default) {
            revealedDeviceID = nil
        }
    }

    private func requestUnlink() {
        revealedDeviceID = nil
        onUnlink()
    }
}
