import Foundation

// MARK: - AppRuntimeManager

/// Manages the lifecycle of all registered ``MaskoSystemApp`` instances.
///
/// `AppRuntimeManager` is the single object responsible for:
/// - **Registering** apps before startup.
/// - **Starting** available apps with a shared ``AppRuntimeContext`` built
///   from the real stores so events route through the production kernel.
/// - **Stopping** all running apps at shutdown.
/// - **Deriving ingestion status** from the set of currently-running apps.
///
/// ## Usage
///
/// ```swift
/// let runtimeManager = AppRuntimeManager(
///     controlPorts: controlPorts,
///     tokenLedger: tokenLedger,
/// )
/// runtimeManager.register(MaskoCoreSystemApp())
/// runtimeManager.register(AgentSystemApp(spec: .codex))
/// // ...
/// try runtimeManager.start(bus: bus)
/// ```
@MainActor
struct AppRuntimeControlPorts {
    let notificationChannel: NotificationChannel
    let interactionLifecycle: InteractionLifecycleChannel
    let mascotSpeechSurface: MascotSpeechSurface
    let hapticFeedbackChannel: HapticFeedbackChannel

    init(
        notificationChannel: NotificationChannel,
        interactionLifecycle: InteractionLifecycleChannel,
        mascotSpeechSurface: MascotSpeechSurface,
        hapticFeedbackChannel: HapticFeedbackChannel
    ) {
        self.notificationChannel = notificationChannel
        self.interactionLifecycle = interactionLifecycle
        self.mascotSpeechSurface = mascotSpeechSurface
        self.hapticFeedbackChannel = hapticFeedbackChannel
    }
}

@MainActor
private struct AppRuntimeStartContext {
    let bus: EventBus
    let controlPorts: AppRuntimeControlPorts
    let mascotControl: AppRuntimeMascotControl
    let interactions: InteractionsContext
    let agentControl: AppRuntimeAgentControl
}

private enum AppRuntimeStartResult: String {
    case started
    case skippedRunning
    case skippedUnavailable
}

@MainActor
final class AppRuntimeManager {
    // MARK: - App registry

    private var registeredApps: [any MaskoSystemApp] = []

    /// Canonical in-memory inventory for the current Desktop lifecycle.
    /// Consumers such as Settings read this inventory.
    var registeredSystemApps: [any MaskoSystemApp] {
        registeredApps
    }

    func registeredApp(id: String) -> (any MaskoSystemApp)? {
        registeredApps.first { $0.id == id }
    }

    // MARK: - Running apps

    /// Apps that were available and successfully started.
    /// Populated by ``start(bus:)`` and cleared by ``stop()``.
    private(set) var runningApps: [any MaskoSystemApp] = []

    // MARK: - Stored deps (used to build AppRuntimeContext in start(bus:))

    // Optional overrides: if nil, start(bus:) uses bus.runtimeControlPorts.
    // Providing nil lets test code call AppRuntimeManager() without real ports.
    private let controlPorts: AppRuntimeControlPorts?
    private var activeControlPorts: AppRuntimeControlPorts?
    private let tokenLedger: TokenLedger?
    private let recordSession: (AgentSessionEvent) -> Void
    private let currentSessionActivity: (AgentSource) -> [AgentSessionActivity]
    private let observeSessionActivity: (
        AgentSource,
        @escaping ([AgentSessionActivity]) -> Void
    ) -> AgentSessionActivitySubscription
    private let stopObservingSessionActivity: (AgentSessionActivitySubscription) -> Void
    private let onPlaceMascot: (MascotPlacementPreference, Bool) -> Void
    private let onMascotSupportsInput: (String) -> Bool
    private let isMascotReactionPending: (String) -> Bool
    private let onUnsupportedMascotPerformance: (
        MascotRequestedInput,
        MascotRuntimeSnapshot?
    ) -> Void
    private var mascotControl: AppRuntimeMascotControl?
    private var committedMascotSnapshot: MascotRuntimeSnapshot?

    var committedMascot: MascotRuntimeSnapshot? { committedMascotSnapshot }

    /// Read-only runtime diagnostics. Mutation remains private to App-scoped
    /// contexts and runtime cleanup.
    var activeMascotRequests: [MascotRequestedInput] {
        mascotControl?.activeRequests ?? []
    }

    var resolvedMascotWinner: MascotRequestedInput? {
        mascotControl?.resolvedWinner
    }

    /// The mascot context the local Masko MCP moves the mascot with (walk,
    /// point, play): its requests go through the same arbiter as an App's,
    /// so they win or wait by priority like every other request.
    func localAgentMascotContext(source: String) -> MascotContext? {
        mascotControl?.context(for: source, currentMascot: { [weak self] in self?.committedMascotSnapshot })
    }

    /// Connector registry the app subscriptions attach to. `nil` skips
    /// connector subscriptions so test code without real connectors still works.
    let connectorRegistry: ConnectorRegistry?

    /// Per-app subscription tokens auto-installed from ``MaskoSystemApp/subscriptions``. Keyed by
    /// app id so we can detach them all in `stop()` without the app having to
    /// track tokens itself.
    private var managedInputSubs: [String: [MascotInputSubscription]] = [:]
    private var managedConnectorSubs: [String: [ConnectorSubscription]] = [:]
    private var managedConnectorLeases: [String: [ConnectorLease]] = [:]

    /// Weak reference to the bus passed to `start(bus:)` so `stop()` can
    /// detach managed input subscriptions even though it takes no arguments.
    private weak var lastBus: EventBus?

    // MARK: - Registration

    /// Add an app to the registry.
    ///
    /// Apps must be registered **before** ``start(bus:)`` is called.
    /// Calling `register` with an app whose `id` is already registered is a
    /// no-op. Duplicate registrations are silently ignored.
    func register(_ app: any MaskoSystemApp) {
        guard !registeredApps.contains(where: { $0.id == app.id }) else { return }
        registeredApps.append(app)
        recordLifecycle(appId: app.id, state: "registered")
    }

    // MARK: - Init

    /// Build the runtime manager with the stores and mascot callbacks needed
    /// to construct a fully-wired ``AppRuntimeContext`` at start time.
    ///
    /// All parameters have default no-op values so tests can call
    /// `AppRuntimeManager()` without real stores. When `controlPorts`
    /// is `nil`, ``start(bus:)`` uses `bus.runtimeControlPorts`. When
    /// `tokenLedger` is `nil`, token recording is a no-op.
    ///
    /// - Parameters:
    ///   - controlPorts: Notification and interaction Control ports.
    ///     Defaults to `nil`; falls back to the bus's Control ports.
    ///   - tokenLedger: Append-only token usage ledger. Defaults to `nil` (no-op).
    init(
        controlPorts: AppRuntimeControlPorts? = nil,
        tokenLedger: TokenLedger? = nil,
        recordSession: @escaping (AgentSessionEvent) -> Void = { _ in },
        currentSessionActivity: @escaping (AgentSource) -> [AgentSessionActivity] = { _ in [] },
        observeSessionActivity: @escaping (
            AgentSource,
            @escaping ([AgentSessionActivity]) -> Void
        ) -> AgentSessionActivitySubscription = { _, _ in .placeholder() },
        stopObservingSessionActivity: @escaping (AgentSessionActivitySubscription) -> Void = { _ in },
        connectorRegistry: ConnectorRegistry? = nil,
        onPlaceMascot: @escaping (MascotPlacementPreference, Bool) -> Void = { _, _ in },
        onMascotSupportsInput: @escaping (String) -> Bool = { _ in true },
        isMascotReactionPending: @escaping (String) -> Bool = { _ in false },
        onUnsupportedMascotPerformance: @escaping (
            MascotRequestedInput,
            MascotRuntimeSnapshot?
        ) -> Void = { _, _ in }
    ) {
        self.controlPorts = controlPorts
        self.tokenLedger = tokenLedger
        self.recordSession = recordSession
        self.currentSessionActivity = currentSessionActivity
        self.observeSessionActivity = observeSessionActivity
        self.stopObservingSessionActivity = stopObservingSessionActivity
        self.connectorRegistry = connectorRegistry
        self.onPlaceMascot = onPlaceMascot
        self.onMascotSupportsInput = onMascotSupportsInput
        self.isMascotReactionPending = isMascotReactionPending
        self.onUnsupportedMascotPerformance = onUnsupportedMascotPerformance
    }

    // MARK: - Lifecycle

    /// Build an ``AppRuntimeContext`` from `bus` and start every registered
    /// app whose ``MaskoSystemApp/isAvailable()`` returns `true`.
    ///
    /// Apps already present in ``runningApps`` are skipped so this method is
    /// safe to call more than once. The second call is a no-op for any app
    /// that started successfully the first time.
    ///
    /// - Parameter bus: The real ``EventBus`` owned by ``AppStore``.
    /// - Throws: Any error thrown by an individual app's ``MaskoSystemApp/start(context:)``.
    func start(bus: EventBus) throws {
        let startContext = try prepareStartContext(bus: bus)

        for app in registeredApps {
            // Skip running apps before availability checks. Some availability
            // probes touch the filesystem or shell out, and a repeated start
            // should be a cheap idempotent no-op.
            guard !runningApps.contains(where: { $0.id == app.id }) else { continue }
            _ = try startRegisteredApp(app, using: startContext)
        }
    }

    private func prepareStartContext(bus: EventBus) throws -> AppRuntimeStartContext {
        if let lastBus, lastBus !== bus {
            throw AppRuntimeManagerError.alreadyStartedWithDifferentBus
        }
        self.lastBus = bus
        connectorRegistry?.setRawInputPublisher { input in
            bus.publish(input)
        }
        // Use injected ports when available; fall back to the bus's Control ports
        // so test code using AppRuntimeManager() gets real backing ports.
        let controlPorts = controlPorts ?? bus.runtimeControlPorts
        activeControlPorts = controlPorts

        let mascotControl: AppRuntimeMascotControl
        if let existingMascotControl = self.mascotControl {
            mascotControl = existingMascotControl
        } else {
            let newMascotControl = AppRuntimeMascotControl(
                publish: { input in bus.publish(input) },
                placeMascot: onPlaceMascot,
                speechSurface: controlPorts.mascotSpeechSurface,
                supportsInput: { [weak self] name in
                    guard let self else { return false }
                    if let committedMascotSnapshot = self.committedMascotSnapshot {
                        return committedMascotSnapshot.inputNames.contains(name)
                    }
                    return self.onMascotSupportsInput(name)
                },
                onUnsupportedPerformance: { [weak self] request in
                    guard let self else { return }
                    self.onUnsupportedMascotPerformance(
                        request,
                        self.committedMascotSnapshot
                    )
                },
                isReactionPending: { [weak self] requestId in
                    self?.isMascotReactionPending(requestId) ?? false
                }
            )
            self.mascotControl = newMascotControl
            mascotControl = newMascotControl
        }

        let interactions = InteractionsContext(
            request: { interaction in await bus.interact(interaction) }
        )

        let agentControl = AppRuntimeAgentControl(
            recordSession: recordSession,
            currentSessionActivity: currentSessionActivity,
            observeSessionActivity: observeSessionActivity,
            stopObservingSessionActivity: stopObservingSessionActivity,
            tokenLedger: tokenLedger,
            interactionLifecycle: controlPorts.interactionLifecycle,
            notificationChannel: controlPorts.notificationChannel
        )

        return AppRuntimeStartContext(
            bus: bus,
            controlPorts: controlPorts,
            mascotControl: mascotControl,
            interactions: interactions,
            agentControl: agentControl
        )
    }

    private func startRegisteredApp(
        _ app: any MaskoSystemApp,
        using startContext: AppRuntimeStartContext
    ) throws -> AppRuntimeStartResult {
        guard !runningApps.contains(where: { $0.id == app.id }) else {
            recordLifecycle(appId: app.id, state: "start_skipped", reason: "already_running")
            return .skippedRunning
        }

        guard app.isAvailable() else {
            recordLifecycle(appId: app.id, state: "start_skipped", reason: "unavailable")
            return .skippedUnavailable
        }

        let mascotContext = startContext.mascotControl.context(
            for: app.id,
            currentMascot: { [weak self] in self?.committedMascotSnapshot }
        )
        let context = AppRuntimeContext(
            mascot: mascotContext,
            interactions: startContext.interactions,
            haptics: HapticsContext(
                _play: { style, key in
                    startContext.controlPorts.hapticFeedbackChannel.request(HapticFeedbackRequest(
                        style: style,
                        source: app.id,
                        key: key
                    ))
                    return true
                }
            ),
            agent: agentContext(
                for: app,
                agentControl: startContext.agentControl,
                mascot: mascotContext
            )
        )

        // Install the app's declarative subscriptions BEFORE
        // calling start(context:), so events that arrive between the two
        // are queued through the registry's fan-out and reach the app's
        // protocol methods. The manager retains the tokens for cleanup.
        installManagedSubscriptions(for: app, context: context, bus: startContext.bus)

        do {
            try performAppCallback(
                appId: app.id,
                kind: "lifecycle",
                name: "start"
            ) {
                try app.start(context: context)
            }
            runningApps.append(app)
            acquireConnectorLeases(for: app)
            recordLifecycle(appId: app.id, state: "running")
            return .started
        } catch {
            detachManagedSubscriptions(for: app.id, bus: startContext.bus)
            if runningApps.isEmpty {
                clearRuntimeBindings(bus: startContext.bus, mascotControl: startContext.mascotControl)
            }
            throw error
        }
    }

    private func agentContext(
        for app: any MaskoSystemApp,
        agentControl: AppRuntimeAgentControl,
        mascot: MascotContext
    ) -> AgentContext {
        guard app is any MaskoAgentSystemApp else {
            return .noop
        }
        // Built-in Agent Apps have a concrete source mapping. Keep custom and
        // test Agent Apps isolated in the unknown source namespace instead of
        // crashing or accidentally observing another App's sessions.
        let source = AgentSource(appId: app.id) ?? .unknown
        return agentControl.context(for: source, mascot: mascot)
    }

    /// Wire each of the app's declared subscriptions to the
    /// corresponding optional protocol method (`onInput`, `onConnectorEvent`,
    /// `onConnectorInteraction`). Tokens are stored for auto-detach on stop.
    private func installManagedSubscriptions(
        for app: any MaskoSystemApp,
        context: AppRuntimeContext,
        bus: EventBus
    ) {
        let appId = app.id
        for sub in app.subscriptions {
            switch sub.kind {
            case .input:
                let name = sub.target
                let token = bus.subscribe(stage: .raw, name: name) { [weak app] input in
                    guard let app else { return }
                    guard let value = input.value else { return }
                    self.performAppCallback(
                        appId: app.id,
                        kind: "input",
                        name: input.name,
                        level: .diagnostic
                    ) {
                        app.onInput(input.name, value: value, context: context)
                    }
                }
                managedInputSubs[appId, default: []].append(token)

            case .connectorEvent:
                guard let registry = self.connectorRegistry else { continue }
                let connectorId = sub.target
                let token = registry.subscribe(
                    connectorId: connectorId,
                    onEvent: { [weak app] (event: AgentEvent) in
                        guard let app else { return }
                        self.performAppCallback(
                            appId: app.id,
                            kind: "connector_event",
                            name: connectorId,
                            level: .diagnostic
                        ) {
                            app.onConnectorEvent(event, from: connectorId, context: context)
                        }
                    },
                    onInteraction: nil as ((ConnectorInteraction) async -> Void)?
                )
                managedConnectorSubs[appId, default: []].append(token)

            case .connectorInteraction:
                guard let registry = self.connectorRegistry else { continue }
                let connectorId = sub.target
                let token = registry.subscribe(
                    connectorId: connectorId,
                    onEvent: nil as ((AgentEvent) -> Void)?,
                    onInteraction: { [weak app] (interaction: ConnectorInteraction) in
                        guard let app else { return }
                        await self.performAsyncAppCallback(
                            appId: app.id,
                            kind: "connector_interaction",
                            name: connectorId,
                            level: .diagnostic
                        ) {
                            await app.onConnectorInteraction(interaction, from: connectorId, context: context)
                        }
                    }
                )
                managedConnectorSubs[appId, default: []].append(token)
            }
        }
    }

    /// Detach every subscription installed for `appId`.
    private func detachManagedSubscriptions(for appId: String, bus: EventBus?) {
        if let inputs = managedInputSubs.removeValue(forKey: appId), let bus {
            for sub in inputs { bus.unsubscribe(sub) }
        }
        if let connectors = managedConnectorSubs.removeValue(forKey: appId),
           let registry = connectorRegistry {
            for sub in connectors { registry.unsubscribe(sub) }
        }
    }

    private func acquireConnectorLeases(for app: any MaskoSystemApp) {
        guard let connectorRegistry else { return }
        let connectorIds = Set(app.subscriptions.compactMap { subscription -> String? in
            switch subscription.kind {
            case .connectorEvent, .connectorInteraction:
                return subscription.target
            case .input:
                return nil
            }
        })
        managedConnectorLeases[app.id] = connectorIds.sorted().compactMap { connectorId in
            connectorRegistry.acquire(connectorId: connectorId, ownerId: app.id)
        }
    }

    private func releaseConnectorLeases(for appId: String) {
        guard let connectorRegistry,
              let leases = managedConnectorLeases.removeValue(forKey: appId) else { return }
        for lease in leases {
            connectorRegistry.release(lease)
        }
    }

    /// Update the mascot visible to apps only after the persistent overlay
    /// runtime commits. A failed or superseded launch never reaches this
    /// boundary.
    /// The desk mascot finished the reactions these one-off requests asked
    /// for, so their requests end.
    func mascotReactionsFinished(requestIds: Set<String>) {
        mascotControl?.reactionFinished(requestIds: requestIds)
    }

    func mascotRuntimeDidCommit(_ snapshot: MascotRuntimeSnapshot) {
        let previous = committedMascotSnapshot
        guard previous != snapshot else { return }
        committedMascotSnapshot = snapshot

        mascotControl?.runtimeMascotDidCommit()
        // The commit dropped every held action, so apps that hold a pose
        // request it again.
        for app in runningApps {
            performAppCallback(
                appId: app.id,
                kind: "mascot",
                name: "changed"
            ) {
                app.onMascotChanged(snapshot)
            }
        }
    }

    /// Stop all running apps and clear both ``runningApps`` and `registeredApps`.
    ///
    /// Clearing `registeredApps` prevents a subsequent ``start(bus:)`` call
    /// from re-registering stale apps from a previous run. The double-start
    /// guard in ``start(bus:)`` is the primary defence, but clearing here is
    /// belt-and-suspenders.
    func stop() {
        let bus = lastBus
        for app in runningApps {
            mascotControl?.clear(source: app.id)
            detachManagedSubscriptions(for: app.id, bus: bus)
            releaseConnectorLeases(for: app.id)
            performAppCallback(
                appId: app.id,
                kind: "lifecycle",
                name: "stop"
            ) {
                app.stop()
            }
            recordLifecycle(appId: app.id, state: "stopped")
        }
        runningApps.removeAll()
        registeredApps.removeAll()
        managedInputSubs.removeAll()
        managedConnectorSubs.removeAll()
        managedConnectorLeases.removeAll()
        clearRuntimeBindings(bus: bus, mascotControl: mascotControl)
    }

    private func clearRuntimeBindings(bus: EventBus?, mascotControl: AppRuntimeMascotControl?) {
        lastBus = nil
        activeControlPorts = nil
        committedMascotSnapshot = nil
        connectorRegistry?.setRawInputPublisher(nil)
        mascotControl?.reset()
        self.mascotControl = nil
    }

    private func performAppCallback<Result>(
        appId: String,
        kind: String,
        name: String,
        level: MaskoTimelineLevel = .detail,
        outcomeForResult: (Result) -> MaskoTimelineOutcome = { _ in .success },
        _ callback: () throws -> Result
    ) rethrows -> Result {
        let operationId = UUID().uuidString
        let startedAt = ProcessInfo.processInfo.systemUptime
        let inheritedContext = MaskoTimelineScope.context
        let started = MaskoDeveloperTimeline.shared.emit(
            .appCallbackStarted,
            source: "app-runtime",
            context: MaskoTimelineContext(
                traceId: inheritedContext?.traceId,
                parentEventId: inheritedContext?.parentEventId,
                operationId: operationId
            ),
            level: level,
            outcome: nil,
            appId: appId,
            details: [
                "callback_kind": .string(kind),
                "callback_name": .string(name)
            ]
        )
        let context = MaskoTimelineContext(
            traceId: started.traceId,
            parentEventId: MaskoDeveloperTimeline.shared.records(level) ? started.eventId : nil,
            operationId: operationId
        )
        return try MaskoTimelineScope.withValue(context) {
            do {
                let result = try callback()
                let outcome = outcomeForResult(result)
                let completionReason: String?
                switch outcome {
                case .success:
                    completionReason = nil
                case .ignored:
                    completionReason = "no_handler"
                default:
                    completionReason = "delivery_rejected"
                }
                MaskoDeveloperTimeline.shared.emit(
                    .appCallbackCompleted,
                    source: "app-runtime",
                    level: level,
                    outcome: outcome,
                    reason: completionReason,
                    appId: appId,
                    durationMilliseconds: Int(
                        (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
                    ),
                    details: [
                        "callback_kind": .string(kind),
                        "callback_name": .string(name)
                    ]
                )
                return result
            } catch {
                MaskoDeveloperTimeline.shared.emit(
                    .appCallbackFailed,
                    source: "app-runtime",
                    level: .core,
                    outcome: .failure,
                    reason: "callback_threw",
                    appId: appId,
                    durationMilliseconds: Int(
                        (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
                    ),
                    details: [
                        "callback_kind": .string(kind),
                        "callback_name": .string(name),
                        "error_type": .string(String(reflecting: type(of: error)))
                    ]
                )
                throw error
            }
        }
    }

    private func performAsyncAppCallback<Result>(
        appId: String,
        kind: String,
        name: String,
        level: MaskoTimelineLevel = .detail,
        _ callback: () async throws -> Result
    ) async rethrows -> Result {
        let operationId = UUID().uuidString
        let startedAt = ProcessInfo.processInfo.systemUptime
        let inheritedContext = MaskoTimelineScope.context
        let started = MaskoDeveloperTimeline.shared.emit(
            .appCallbackStarted,
            source: "app-runtime",
            context: MaskoTimelineContext(
                traceId: inheritedContext?.traceId,
                parentEventId: inheritedContext?.parentEventId,
                operationId: operationId
            ),
            level: level,
            outcome: nil,
            appId: appId,
            details: [
                "callback_kind": .string(kind),
                "callback_name": .string(name)
            ]
        )
        let context = MaskoTimelineContext(
            traceId: started.traceId,
            parentEventId: MaskoDeveloperTimeline.shared.records(level) ? started.eventId : nil,
            operationId: operationId
        )
        return try await MaskoTimelineScope.withValue(context) {
            do {
                let result = try await callback()
                MaskoDeveloperTimeline.shared.emit(
                    .appCallbackCompleted,
                    source: "app-runtime",
                    level: level,
                    appId: appId,
                    durationMilliseconds: Int(
                        (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
                    ),
                    details: [
                        "callback_kind": .string(kind),
                        "callback_name": .string(name)
                    ]
                )
                return result
            } catch {
                MaskoDeveloperTimeline.shared.emit(
                    .appCallbackFailed,
                    source: "app-runtime",
                    outcome: .failure,
                    reason: "callback_threw",
                    appId: appId,
                    durationMilliseconds: Int(
                        (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
                    ),
                    details: [
                        "callback_kind": .string(kind),
                        "callback_name": .string(name),
                        "error_type": .string(String(reflecting: type(of: error)))
                    ]
                )
                throw error
            }
        }
    }

    private func recordLifecycle(
        appId: String,
        state: String,
        reason: String? = nil,
        outcome: MaskoTimelineOutcome = .success
    ) {
        MaskoDeveloperTimeline.shared.emit(
            .appLifecycleChanged,
            source: "app-runtime",
            outcome: outcome,
            reason: reason,
            appId: appId,
            details: ["state": .string(state)]
        )
    }
}

enum AppRuntimeManagerError: Error, Equatable {
    case alreadyStartedWithDifferentBus
}
