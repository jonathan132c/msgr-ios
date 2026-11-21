#if DEBUG
    import Foundation
    #if os(iOS)
        import UIKit
    #endif

    /// DEBUG builds only (MSGR-23.12-IOS AC7): the story stage's VoiceOver actions as UIKit's accessibility tree
    /// exposes them. XCUITest has no API to perform a custom action, so the probe walks the app's own tree to the
    /// element identified `story-viewer-stage`, lists its custom actions and performs one by name as VoiceOver would.
    /// Every miss reads as a "missing …" result, so a test over a stage without the actions fails loudly.
    @MainActor
    enum UITestStoryStageActions {
        static let stageIdentifier = "story-viewer-stage"

        /// The stage's custom action names, sorted (SwiftUI's order is its own) and comma-joined, or what was missing.
        static func names() -> String {
            #if os(iOS)
                let stage: NSObject
                switch findStage() {
                case let .success(found): stage = found
                case let .failure(missing): return missing.description
                }
                let names = (stage.accessibilityCustomActions ?? []).map(\.name).sorted()
                return names.isEmpty ? "missing actions" : names.joined(separator: ",")
            #else
                return "unsupported"
            #endif
        }

        /// Performs the stage's custom action `name`: "performed <name>", or what was missing.
        static func perform(_ name: String) -> String {
            #if os(iOS)
                let stage: NSObject
                switch findStage() {
                case let .success(found): stage = found
                case let .failure(missing): return missing.description
                }
                guard let action = stage.accessibilityCustomActions?.first(where: { $0.name == name }) else {
                    return "missing \(name)"
                }
                if let handler = action.actionHandler {
                    return handler(action) ? "performed \(name)" : "refused \(name)"
                }
                guard let target = action.target as? NSObject else { return "missing handler" }
                _ = target.perform(action.selector, with: action)
                return "performed \(name)"
            #else
                return "unsupported"
            #endif
        }

        #if os(iOS)
            /// No stage in the tree: how many nodes the walk reached and the identifiers it saw, so a failing test
            /// says whether the tree was unreadable or the stage absent.
            private struct StageMissing: Error, CustomStringConvertible {
                let walked: Int
                let identifiers: [String]

                var description: String {
                    "missing stage (walked \(walked), ids \(identifiers.joined(separator: ",")))"
                }
            }

            private static func findStage() -> Result<NSObject, StageMissing> {
                var visited = Set<ObjectIdentifier>()
                var identifiers: [String] = []
                for scene in UIApplication.shared.connectedScenes {
                    guard let windowScene = scene as? UIWindowScene else { continue }
                    for window in windowScene.windows {
                        if let found = find(in: window, visited: &visited, identifiers: &identifiers) {
                            return .success(found)
                        }
                    }
                }
                return .failure(StageMissing(walked: visited.count, identifiers: identifiers))
            }

            /// Depth-first over accessibility children (explicit elements or the indexed container API) and subviews.
            private static func find(
                in node: NSObject, visited: inout Set<ObjectIdentifier>, identifiers: inout [String]
            ) -> NSObject? {
                guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
                if let identifier = identifier(of: node), !identifier.isEmpty {
                    if identifier == stageIdentifier {
                        return node
                    }
                    identifiers.append(identifier)
                }
                for child in children(of: node) {
                    if let found = find(in: child, visited: &visited, identifiers: &identifiers) {
                        return found
                    }
                }
                return nil
            }

            /// SwiftUI's accessibility nodes answer `accessibilityIdentifier` without formally adopting
            /// `UIAccessibilityIdentification`, so the getter is asked for by selector.
            private static func identifier(of node: NSObject) -> String? {
                if let identified = node as? UIAccessibilityIdentification {
                    return identified.accessibilityIdentifier
                }
                let getter = NSSelectorFromString("accessibilityIdentifier")
                guard node.responds(to: getter) else { return nil }
                return node.perform(getter)?.takeUnretainedValue() as? String
            }

            private static func children(of node: NSObject) -> [NSObject] {
                var children: [NSObject] = []
                if let elements = node.accessibilityElements {
                    children += elements.compactMap { $0 as? NSObject }
                } else {
                    let count = node.accessibilityElementCount()
                    if count != NSNotFound, count > 0 {
                        children += (0 ..< count).compactMap { node.accessibilityElement(at: $0) as? NSObject }
                    }
                }
                if let view = node as? UIView {
                    children += view.subviews
                }
                return children
            }
        #endif
    }
#endif
