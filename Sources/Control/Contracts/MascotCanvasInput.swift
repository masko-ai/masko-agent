import Foundation

/// Graph-facing input names delivered to the mascot canvas.
///
/// These are not raw facts. They are resolved inputs such as `behavior::*`
/// values and mascot-specific `action::*` values.
enum MascotCanvasInput {
    /// The inputs a move of the canvas listens to: what the mascot can play.
    /// A declared input no move uses plays nothing, so it does not count
    /// (canvases keep names left behind by poses that were removed).
    static func names(in config: MaskoAnimationConfig) -> Set<String> {
        var names = Set<String>()
        for edge in config.edges {
            names.formUnion(edge.conditions?.map(\.input) ?? [])
            names.formUnion(edge.conditionGroups?.flatMap { $0.map(\.input) } ?? [])
        }
        return names
    }

    enum Behavior {
        static let prefix = "behavior::"
        static let hasActive = "\(prefix)hasActive"
        static let exclusive = "\(prefix)exclusive"
        static let priority = "\(prefix)priority"

        static func inputName(for family: MascotBehaviorFamily) -> String {
            inputName(for: family.rawValue)
        }

        static func inputName(for rawValue: String) -> String {
            "\(prefix)\(rawValue)"
        }

        static func rawName(from inputName: String) -> String {
            inputName.hasPrefix(prefix)
                ? String(inputName.dropFirst(prefix.count))
                : inputName
        }

        static var metadataInputNames: [String] {
            [
                hasActive,
                exclusive,
                priority
            ]
        }
    }

    enum Action {
        static let prefix = "action::"

        static func inputName(for action: String) -> String {
            action.hasPrefix(prefix) ? action : "\(prefix)\(action)"
        }

        static func rawName(from inputName: String) -> String {
            inputName.hasPrefix(prefix)
                ? String(inputName.dropFirst(prefix.count))
                : inputName
        }
    }

}
