import Testing
@testable import masko

@MainActor
@Suite("ConnectorRegistry lifecycle")
struct ConnectorRegistryLifecycleTests {
    final class RecordingConnector: Connector {
        let id: String
        var failuresRemaining: Int
        private(set) var startCount = 0
        private(set) var stopCount = 0

        init(id: String = "test-connector", failuresRemaining: Int = 0) {
            self.id = id
            self.failuresRemaining = failuresRemaining
        }

        func start() throws {
            startCount += 1
            if failuresRemaining > 0 {
                failuresRemaining -= 1
                throw TestError.startFailed
            }
        }

        func stop() {
            stopCount += 1
        }
    }

    enum TestError: Error {
        case startFailed
    }

    @Test("first owner starts once and duplicate owner is idempotent")
    func firstAndDuplicateOwner() {
        let registry = ConnectorRegistry()
        let connector = RecordingConnector()
        registry.register(connector)

        let first = registry.acquire(connectorId: connector.id, ownerId: "app-a")
        let duplicate = registry.acquire(connectorId: connector.id, ownerId: "app-a")

        #expect(first == duplicate)
        #expect(connector.startCount == 1)
        #expect(registry.ownerCount(connectorId: connector.id) == 1)
        #expect(registry.isActive(connectorId: connector.id))
    }

    @Test("shared connector stops only after final owner")
    func sharedOwnership() {
        let registry = ConnectorRegistry()
        let connector = RecordingConnector()
        registry.register(connector)
        let first = registry.acquire(connectorId: connector.id, ownerId: "app-a")!
        let second = registry.acquire(connectorId: connector.id, ownerId: "app-b")!

        registry.release(first)
        #expect(connector.stopCount == 0)
        #expect(registry.isActive(connectorId: connector.id))

        registry.release(second)
        #expect(connector.stopCount == 1)
        #expect(!registry.isActive(connectorId: connector.id))
    }

    @Test("failed start keeps demand and explicit retry activates")
    func failedStartRetry() {
        let registry = ConnectorRegistry()
        let connector = RecordingConnector(failuresRemaining: 1)
        registry.register(connector)

        _ = registry.acquire(connectorId: connector.id, ownerId: "app-a")
        #expect(registry.ownerCount(connectorId: connector.id) == 1)
        #expect(!registry.isActive(connectorId: connector.id))

        registry.retryInactiveDemandedConnectors()
        #expect(connector.startCount == 2)
        #expect(registry.isActive(connectorId: connector.id))
    }

    @Test("unknown demand is not retained")
    func unknownDemand() {
        let registry = ConnectorRegistry()
        #expect(registry.acquire(connectorId: "missing", ownerId: "app") == nil)
        #expect(registry.ownerCount(connectorId: "missing") == 0)
    }

    @Test("active demanded connector cannot be replaced")
    func demandedReplacementRejected() {
        let registry = ConnectorRegistry()
        let first = RecordingConnector()
        let replacement = RecordingConnector()
        registry.register(first)
        _ = registry.acquire(connectorId: first.id, ownerId: "app")

        registry.register(replacement)

        #expect(registry.connector(id: first.id) === first)
        #expect(replacement.startCount == 0)
    }

    @Test("stopAll clears active state and owner demand")
    func stopAllClearsState() {
        let registry = ConnectorRegistry()
        let connector = RecordingConnector()
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "app")

        registry.stopAll()

        #expect(connector.stopCount == 1)
        #expect(!registry.isActive(connectorId: connector.id))
        #expect(registry.ownerCount(connectorId: connector.id) == 0)
    }
}
