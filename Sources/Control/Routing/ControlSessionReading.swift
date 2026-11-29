import Foundation

@MainActor
protocol ControlSessionReading: AnyObject {
    var sessions: [AgentSession] { get }
    var activeSessions: [AgentSession] { get }
    var runningSessions: [AgentSession] { get }
    var totalActiveSubagents: Int { get }
    var totalCompactCount: Int { get }
}
