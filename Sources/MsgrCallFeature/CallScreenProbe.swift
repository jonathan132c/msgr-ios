import SwiftUI

// MSGR-32.9-IOS: what the call screen drew, for the app-hosted `CallScreenRegularTests` (DEBUG only; nothing in the
// app reads it, and Release builds compile every hook below to nothing). It reports which layout appeared with the
// identity of the `CallModel` it reads, and each tagged element's label, selected state and window frame, so a test
// MEASURES the layout instead of searching for views.
#if DEBUG
    @MainActor
    enum CallScreenProbe {
        enum Layout: Equatable {
            case compact
            case regular
        }

        /// Called with each layout that appeared and the model it reads.
        static var onLayout: ((Layout, ObjectIdentifier) -> Void)?
        /// Called with an element's identifier, label, selected state and window frame whenever one changes.
        static var onElement: ((String, String, Bool, CGRect) -> Void)?
        /// Called with an element's identifier when it leaves the screen.
        static var onElementGone: ((String) -> Void)?
    }

    private struct CallElementReport: Equatable {
        let id: String
        let label: String
        let selected: Bool
        let frame: CGRect
    }

    private struct CallElementProbe: ViewModifier {
        let id: String
        let label: String
        let selected: Bool
        @State private var frame = CGRect.zero

        func body(content: Content) -> some View {
            let report = CallElementReport(id: id, label: label, selected: selected, frame: frame)
            return content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .onChange(of: report, initial: true) { _, report in
                    guard report.frame != .zero else { return }
                    CallScreenProbe.onElement?(report.id, report.label, report.selected, report.frame)
                }
                .onDisappear { CallScreenProbe.onElementGone?(id) }
        }
    }

    /// Reports a layout once per view instance, when it first lays out (a new instance per size-class flip).
    private struct CallLayoutProbe: ViewModifier {
        let layout: CallScreenLayout
        let model: ObjectIdentifier
        @State private var reported = false

        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                guard !reported else { return }
                reported = true
                CallScreenProbe.onLayout?(layout.probeLayout, model)
            }
        }
    }
#endif

extension View {
    /// Reports this element to `CallScreenProbe` (DEBUG only; a no-op in Release).
    func callScreenProbe(id: String, label: String, selected: Bool = false) -> some View {
        #if DEBUG
            modifier(CallElementProbe(id: id, label: label, selected: selected))
        #else
            self
        #endif
    }

    /// Reports the layout this screen drew (DEBUG only; a no-op in Release).
    func callScreenLayoutProbe(_ layout: CallScreenLayout, model: CallModel) -> some View {
        #if DEBUG
            modifier(CallLayoutProbe(layout: layout, model: ObjectIdentifier(model)))
        #else
            self
        #endif
    }
}

/// Which call layout a screen drew.
enum CallScreenLayout {
    case compact
    case regular

    #if DEBUG
        @MainActor
        var probeLayout: CallScreenProbe.Layout {
            switch self {
            case .compact: .compact
            case .regular: .regular
            }
        }
    #endif
}
