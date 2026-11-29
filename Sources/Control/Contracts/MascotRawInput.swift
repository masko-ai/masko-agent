import Foundation

/// Stable raw input names produced before Control behavior arbitration.
///
/// Raw inputs are facts from connectors, OS observers, environment observers,
/// notification projections, physics, and direct mascot interaction. They are
/// not canvas-safe inputs. Resolved mascot input vocabulary lives in
/// ``MascotCanvasInput`` as `behavior::*` and `action::*`.
///
/// App/control code may observe these facts and decide to submit semantic
/// behavior requests. A name such as `agent::isWorking` is raw only when it is
/// a connector/runtime fact produced before arbitration. The resolved mascot
/// request remains `behavior::working`.
enum MascotRawInput {
    enum Namespace {
        static let activity = "activity"
        static let agent = "agent"
        static let app = "app"
        static let clipboard = "clipboard"
        static let claudeCode = "claudeCode"
        static let display = "display"
        static let env = "env"
        static let hardware = "hardware"
        static let interactive = "interactive"
        static let mascot = "mascot"
        static let motion = "motion"
        static let network = "network"
        static let node = "node"
        static let notification = "notification"
        static let other = "other"
        static let physics = "physics"
        static let session = "session"
        static let system = "system"
        static let time = "time"

        static let agentPrefix = "\(agent)::"
        static let claudeCodePrefix = "\(claudeCode)::"
    }

    enum Notification {
        static let prefix = "\(Namespace.notification)::"
    }

    /// Direct user interaction with the mascot overlay before app arbitration.
    ///
    /// These are raw facts. System apps translate them into portable
    /// `behavior::*` or mascot-specific `action::*` requests for the canvas.
    enum Interactive {
        static let prefix = "\(Namespace.interactive)::"
        static let hovering = "\(prefix)hovering"
        static let hoverStart = "\(prefix)hoverStart"
        static let hoverEnd = "\(prefix)hoverEnd"
        static let clicked = "\(prefix)clicked"
        static let doubleClicked = "\(prefix)doubleClicked"
        static let grabbing = "\(prefix)grabbing"
        static let pickedUp = "\(prefix)pickedUp"
        static let dropped = "\(prefix)dropped"
        static let flung = "\(prefix)flung"
        static let heldShaking = "\(prefix)heldShaking"
        static let heldShakeIntensity = "\(prefix)heldShakeIntensity"
    }

    /// Laptop/device motion facts before app arbitration.
    ///
    /// These can still be delivered to legacy canvases for compatibility, but
    /// new marketplace graphs should normally consume the app-resolved
    /// `behavior::*` or `action::*` requests derived from these facts.
    enum Motion {
        static let prefix = "\(Namespace.motion)::"
        static let slapped = "\(prefix)slapped"
        static let slapMagnitude = "\(prefix)slapMagnitude"
        static let shaken = "\(prefix)shaken"
        static let shakeIntensity = "\(prefix)shakeIntensity"
        static let tiltX = "\(prefix)tiltX"
        static let tiltY = "\(prefix)tiltY"
        static let tilting = "\(prefix)tilting"
        static let tiltIntensity = "\(prefix)tiltIntensity"
    }

    /// Mascot runtime facts and playback events published before arbitration.
    ///
    /// Playback inputs such as `nodeEntered::*` and `edgeStarted::*` are
    /// event notifications for apps and logs. They mean "this just played",
    /// not "this condition remains true", and should not be used as durable
    /// canvas graph conditions.
    enum Mascot {
        static let prefix = "\(Namespace.mascot)::"
        /// Playback telemetry emitted when the overlay enters a node. These
        /// names are event-style raw inputs for apps to observe through the
        /// bus; they are not forwarded to the canvas as durable graph state.
        static let nodeEnteredLooping = "\(prefix)nodeEnteredLooping"

        /// Event-style playback telemetry emitted by the overlay after a node
        /// is entered. Apps can subscribe to this to commit work only after an
        /// animation actually played.
        static func nodeEntered(_ nodeId: String) -> String {
            "\(prefix)nodeEntered::\(nodeId)"
        }

        /// Event-style playback telemetry keyed by normalized display name.
        static func nodeEnteredName(_ nodeName: String) -> String {
            "\(prefix)nodeEnteredName::\(normalizedNodeName(nodeName))"
        }

        /// Event-style playback telemetry emitted when an edge video starts.
        static func edgeStarted(_ edgeId: String) -> String {
            "\(prefix)edgeStarted::\(edgeId)"
        }

        /// Event-style playback telemetry emitted when an edge video ends.
        static func edgeEnded(_ edgeId: String) -> String {
            "\(prefix)edgeEnded::\(edgeId)"
        }

        /// Event-style playback telemetry emitted when an edge video times out.
        static func edgeTimedOut(_ edgeId: String) -> String {
            "\(prefix)edgeTimedOut::\(edgeId)"
        }

        static func normalizedNodeName(_ nodeName: String) -> String {
            String(nodeName
                .lowercased()
                .map { character in
                    character.isLetter || character.isNumber ? character : "-"
                }
                .split(separator: "-")
                .joined(separator: "-"))
        }
    }

    static func sourceHasUnread(_ source: String) -> String {
        "\(source)::hasUnread"
    }

    /// Per-source unread flags, the only notification facts apps read as raw
    /// inputs. Pending request state stays inside notification routing and
    /// never becomes a canvas input.
    static func unreadInputs(_ counts: NotificationCounts) -> [String: ConditionValue] {
        var inputs: [String: ConditionValue] = [:]
        for (source, unread) in counts.unreadBySource {
            inputs[sourceHasUnread(source)] = .bool(unread > 0)
        }
        return inputs
    }
}
