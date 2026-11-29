import XCTest
@testable import masko

/// Tests for direct plugin ask display models used by the current Control read model.
@MainActor
final class PluginAskDisplayTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var store: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() async throws {
        store.stopTimers()
        store = nil
        sandbox.cleanup()
        sandbox = nil
    }

    private func makeAsk(
        pluginId: String = "test.plugin",
        title: String = "Pick one",
        body: String? = "Please choose",
        options: [AskOption] = [
            AskOption(label: "yes", description: "go ahead"),
            AskOption(label: "no", description: nil),
        ],
        transport: MockResponseTransport = MockResponseTransport()
    ) throws -> AskInteractionDisplay {
        let id = try XCTUnwrap(store.controlInteractionChannel.addAsk(
            pluginId: pluginId,
            title: title,
            body: body,
            options: options,
            allowTextInput: true,
            transport: transport
        ))
        return try XCTUnwrap(store.askDisplay(for: id))
    }

    func testDisplayCarriesTitleAndOptions() throws {
        let ask = try makeAsk(
            title: "Choose a branch",
            options: [
                AskOption(label: "main", description: "stable"),
                AskOption(label: "dev", description: nil),
            ]
        )

        let questions = ask.content.questions
        XCTAssertEqual(questions.count, 1)
        let first = questions[0]
        XCTAssertEqual(first.question, "Choose a branch")
        XCTAssertEqual(first.options.count, 2)
        XCTAssertEqual(first.options[0].label, "main")
        XCTAssertEqual(first.options[0].description, "stable")
        XCTAssertEqual(first.options[1].label, "dev")
        XCTAssertNil(first.options[1].description)
        XCTAssertFalse(first.multiSelect)
    }

    func testHeaderFallsBackToPluginIdWhenCapabilityIdMissing() throws {
        let ask = try makeAsk(pluginId: "the.plugin", options: [AskOption(label: "ok", description: nil)])

        let first = try XCTUnwrap(ask.content.questions.first)
        XCTAssertEqual(first.header, "the.plugin")
    }

    func testAskBuildsDisplayStateAndContentForViews() throws {
        let ask = try makeAsk(
            pluginId: "calendar",
            title: "Move meeting?",
            options: [AskOption(label: "yes", description: "Reschedule")]
        )

        XCTAssertEqual(ask.state.requestStyle, .question)
        XCTAssertEqual(ask.state.toolName, "AskUserQuestion")

        let content = ask.content
        XCTAssertEqual(content.id, ask.id)
        XCTAssertEqual(content.questions.first?.header, "calendar")
        XCTAssertEqual(content.questions.first?.question, "Move meeting?")
        XCTAssertEqual(content.questions.first?.options.first?.description, "Reschedule")
        XCTAssertEqual(content.fullToolInputText, "Please choose")
    }

    // MARK: - sendChoice round-trip

    func testResolveAskViaStoreCallsTransportSendChoice() async throws {
        let transport = MockResponseTransport()
        let ask = try makeAsk(transport: transport)

        store.controlResponseResolver.resolveAsk(id: ask.id, choice: "yes", text: nil)

        // MockResponseTransport dispatches decision appends via a
        // Task @MainActor hop — yield once so the queued work runs.
        await Task.yield()
        await Task.yield()

        // Default sendChoice extension falls back to sendDecision(.allow)
        // for non-"deny" labels.
        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

}
