import AppKit
import SwiftUI

/// Compact stats pill displayed above the mascot overlay.
///
/// Light work chrome: white capsule, hairline border, Sumi text. Status
/// colors are deliberate - success ink for the session dot and running bolt,
/// muted for subagents, warning ink for compacts, Daidai for pending
/// interactions. This pill remains the ONLY auto-hiding overlay element;
/// visibility is owned by `displayState.isVisible` and must not change here.
struct StatsOverlayView: View {
    let agentStatsChannel: AgentStatsDisplayChannel
    let controlFocusSurface: ControlFocusSurface

    @State private var isHovering = false

    var body: some View {
        #if DEBUG
        let _ = DebugSwiftUIChanges.isEnabled ? Self._printChanges() : ()
        let _ = PerfMonitor.shared.track(.viewBodyStatsOverlay)
        #endif
        let displayState = agentStatsChannel.displayState
        let stats = displayState.stats
        let activeSubagents = stats.activeSubagentCount
        let compactCount = stats.compactCount
        let activeInteractions = stats.activeInteractionCount
        let runningSessions = stats.runningSessionCount

        if displayState.isVisible {
            HStack(spacing: 8) {
                // Agents running now; subagents are not counted here. With 2+
                // Claude accounts, one dot per account driving a session
                // comes first, in the account's badge color.
                if !stats.activeAccountColorNames.isEmpty {
                    HStack(spacing: 2) {
                        ForEach(
                            Array(stats.activeAccountColorNames.enumerated()),
                            id: \.offset
                        ) { _, colorName in
                            Circle()
                                .fill(ClaudeAccountRegistry.color(named: colorName))
                                .frame(width: 6, height: 6)
                        }
                    }
                }
                if runningSessions > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(MaskoType.metadata)
                            .foregroundStyle(Constants.successGreen)
                        Text("\(runningSessions)")
                    }
                }

                // Subagents those agents started (only if > 0), smaller and muted.
                if activeSubagents > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.branch")
                        Text("+\(activeSubagents)")
                    }
                    .foregroundStyle(CansonCeremony.textMuted)
                }

                // Compacts (only if > 0)
                if compactCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(MaskoType.metadata)
                            .foregroundStyle(Constants.warningYellow)
                        Text("\(compactCount)")
                    }
                }

                // Active interactions (only if > 0)
                if activeInteractions > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "hand.raised.fill")
                            .font(MaskoType.metadata)
                            .foregroundStyle(Constants.orangePrimary)
                        Text("\(activeInteractions)")
                    }
                }
            }
            .font(MaskoType.metadata.monospacedDigit())
            .foregroundStyle(CansonCeremony.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                ZStack {
                    CansonCeremony.panel
                    if isHovering { Color.white.opacity(0.10) }
                }
            )
            .clipShape(Capsule())
            .overlay(Capsule().stroke(CansonCeremony.border, lineWidth: 1))
            // The hairline border alone separates the pill from any
            // wallpaper - shadows rendered as a dark halo on the overlay.
            .contentShape(Capsule())
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onTapGesture {
                controlFocusSurface.focusActiveSessionSummary(surface: .statsPill)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityLabel(
                runningSessions: runningSessions,
                activeSubagents: activeSubagents,
                compactCount: compactCount,
                activeInteractions: activeInteractions
            ))
        } else {
            EmptyView()
        }
    }

    static func accessibilityLabel(
        runningSessions: Int,
        activeSubagents: Int,
        compactCount: Int,
        activeInteractions: Int
    ) -> String {
        var parts = ["\(runningSessions) agent\(runningSessions == 1 ? "" : "s") running"]
        if activeSubagents > 0 { parts.append("\(activeSubagents) subagent\(activeSubagents == 1 ? "" : "s")") }
        if compactCount > 0 { parts.append("\(compactCount) compacting") }
        if activeInteractions > 0 { parts.append("\(activeInteractions) pending interaction\(activeInteractions == 1 ? "" : "s")") }
        return "Agent stats: " + parts.joined(separator: ", ")
    }
}
