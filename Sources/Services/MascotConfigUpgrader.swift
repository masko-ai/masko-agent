import Foundation

/// One-way upgrades for mascot configs created before the current canvas input
/// contract. The upgrader is intentionally narrow: it keeps old Claude Code
/// template behavior, node-timer canvases, and the retired App-facing
/// `behavior::interact` alias working without translating raw interaction or
/// physics facts into graph-facing inputs.
enum MascotConfigUpgrader {
    static func upgrade(_ config: MaskoAnimationConfig) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: config.version,
            name: config.name,
            initialNode: config.initialNode,
            autoPlay: config.autoPlay,
            nodes: config.nodes,
            edges: config.edges.map(upgradeEdge),
            inputs: config.inputs?.map(upgradeInput),
            physics: config.physics,
            presentation: config.presentation
        )
    }

    static func needsUpgrade(_ config: MaskoAnimationConfig) -> Bool {
        config.edges.contains(where: edgeNeedsUpgrade)
            || config.inputs?.contains { inputName(for: $0.name) != $0.name } == true
    }

    static func upgradeCondition(_ condition: MaskoAnimationCondition) -> MaskoAnimationCondition {
        MaskoAnimationCondition(
            input: inputName(for: condition.input),
            op: condition.op,
            value: condition.value
        )
    }

    private static func upgradeEdge(_ edge: MaskoAnimationEdge) -> MaskoAnimationEdge {
        var edge = edge
        edge.conditions = edge.conditions?.map(upgradeCondition)
        edge.conditionGroups = edge.conditionGroups?.map { group in
            group.map(upgradeCondition)
        }
        return edge
    }

    private static func upgradeInput(_ input: MaskoAnimationInput) -> MaskoAnimationInput {
        MaskoAnimationInput(
            name: inputName(for: input.name),
            type: input.type,
            defaultValue: input.defaultValue,
            system: input.system
        )
    }

    private static func edgeNeedsUpgrade(_ edge: MaskoAnimationEdge) -> Bool {
        edge.conditions?.contains(where: conditionNeedsUpgrade) == true
            || edge.conditionGroups?.contains { group in
                group.contains(where: conditionNeedsUpgrade)
            } == true
    }

    private static func conditionNeedsUpgrade(_ condition: MaskoAnimationCondition) -> Bool {
        inputName(for: condition.input) != condition.input
    }

    /// The current name of an input a saved canvas may still use.
    static func inputName(for name: String) -> String {
        if name.hasPrefix(MascotRawInput.Namespace.claudeCodePrefix) {
            let suffix = String(name.dropFirst(MascotRawInput.Namespace.claudeCodePrefix.count))
            if let behaviorInput = legacyClaudeBehaviorInputs[suffix] {
                return behaviorInput
            }
            return name
        }

        switch name {
        case "loopCount":
            return "node::loopCount"
        case "nodeTime":
            return "node::nodeTime"
        case "agent::isIdle":
            return MascotBehaviorFamily.rest.inputName
        case "agent::isWorking":
            return MascotBehaviorFamily.working.inputName
        case "agent::isAlert", "agent::hasPending":
            return MascotBehaviorFamily.attention.inputName
        case "agent::isCompacting":
            return MascotBehaviorFamily.waiting.inputName
        case "behavior::interact":
            return MascotBehaviorFamily.attention.inputName
        default:
            return name
        }
    }

    private static let legacyClaudeBehaviorInputs: [String: String] = [
        "isIdle": MascotBehaviorFamily.rest.inputName,
        "isWorking": MascotBehaviorFamily.working.inputName,
        "isAlert": MascotBehaviorFamily.attention.inputName,
        "isCompacting": MascotBehaviorFamily.waiting.inputName,
        "hasPending": MascotBehaviorFamily.attention.inputName,
    ]

}
