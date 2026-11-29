import Foundation

struct AgentSessionReconciliationPolicy {
    let source: AgentSource
    let staleAfter: TimeInterval
    let runningSilenceTimeout: TimeInterval?
    let transcriptRecentGrace: TimeInterval?
    /// A running session whose transcript has not changed for this long, and
    /// that sent nothing meanwhile, missed its Stop (Masko was closed when the
    /// turn ended): it is idle. Nil for agents without a transcript.
    var runningTranscriptQuietAfter: TimeInterval? = nil
    let processMatchers: [[String]]

    static let defaults: [AgentSessionReconciliationPolicy] = [
        .claudeCode,
        .codex,
        .kimiCode,
        .grokBuild,
        .openCode,
        .cursor,
        .hermes,
    ]

    static let claudeCode = AgentSessionReconciliationPolicy(
        source: .claudeCode,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: 300,
        runningTranscriptQuietAfter: 600,
        // `-x claude` alone misses real installs: the CLI is frequently a
        // node-hosted process whose argv is `.../bin/claude` rather than a
        // process literally named `claude`. Mirror Codex's broader matcher set
        // with `-f` (full-argv) patterns scoped tightly enough to avoid
        // matching unrelated node processes. Any one match keeps the session.
        processMatchers: [
            ["-x", "claude"],
            ["-f", "claude-code"],
            ["-f", "bin/claude"],
            ["-f", "Claude.app"],
        ]
    )

    static let codex = AgentSessionReconciliationPolicy(
        source: .codex,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: 300,
        runningTranscriptQuietAfter: 600,
        processMatchers: [
            ["-x", "codex"],
            ["-x", "Codex"],
            ["-f", "codex_cli_rs"],
            ["-f", "Codex.app"],
            ["-f", "Codex Desktop"],
        ]
    )

    static let kimiCode = AgentSessionReconciliationPolicy(
        source: .kimiCode,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: nil,
        processMatchers: [
            ["-x", "kimi"],
            ["-f", "kimi-code"],
            ["-f", "bin/kimi"],
        ]
    )

    static let grokBuild = AgentSessionReconciliationPolicy(
        source: .grokBuild,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: nil,
        processMatchers: [
            ["-x", "grok"],
            ["-f", ".grok/bin/grok"],
            ["-f", "grok agent"],
        ]
    )

    static let openCode = AgentSessionReconciliationPolicy(
        source: .openCode,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: nil,
        processMatchers: [
            ["-x", "opencode"],
            ["-f", "bin/opencode"],
            ["-f", "OpenCode"],
        ]
    )

    static let cursor = AgentSessionReconciliationPolicy(
        source: .cursor,
        staleAfter: 3600,
        runningSilenceTimeout: 30,
        transcriptRecentGrace: nil,
        processMatchers: [
            ["-x", "Cursor"],
            ["-f", "Cursor.app"],
        ]
    )

    static let hermes = AgentSessionReconciliationPolicy(
        source: .hermes,
        staleAfter: 3600,
        runningSilenceTimeout: nil,
        transcriptRecentGrace: nil,
        processMatchers: [
            ["-x", "hermes"],
            ["-f", "hermes-agent"],
            ["-f", "Hermes.app"],
        ]
    )
}
