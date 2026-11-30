import Foundation

@MainActor
protocol ControlSessionReading: AnyObject {
    var sessions: [AgentSession] { get }
    var activeSessions: [AgentSession] { get }
}
