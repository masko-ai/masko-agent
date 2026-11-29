import XCTest
@testable import masko

@MainActor
final class MascotMailboxTests: XCTestCase {
    func testInboxDecodesRequestsAndVisits() throws {
        let json = """
        {"data":{"contact_requests":[{"from":"alice","from_name":"Alice","requested_at":"2026-11-27"}],
        "visits":[{"id":"v1","from_address":"alice","from_name":"Alice","mascot_link":"https://api.masko.ai/v1/public/canvases/x/delivery","message":"Lunch?","voice_clip_url":null,"reply_to":null}]}}
        """
        let result: Result<MascotMailboxClient.Inbox, MascotMailboxClient.Failure> =
            MascotMailboxClient.decode(Data(json.utf8), status: 200)
        let inbox = try result.get()
        XCTAssertEqual(inbox.contactRequests, [.init(from: "alice", fromName: "Alice")])
        XCTAssertEqual(inbox.visits.first?.message, "Lunch?")
        XCTAssertEqual(inbox.visits.first?.fromAddress, "alice")
    }

    func testTheMailboxWaitsLongerWhileMaskoCannotAnswer() {
        XCTAssertEqual(MascotMailboxPoller.nextInterval(after: 20, succeeded: false), 40)
        XCTAssertEqual(MascotMailboxPoller.nextInterval(after: 400, succeeded: false), 600)
        XCTAssertEqual(MascotMailboxPoller.nextInterval(after: 600, succeeded: true), 20)
    }

    func testRefusalCarriesTheServerMessage() {
        let json = #"{"error":{"code":"rate_limited","message":"Daily visit limit reached. Try again tomorrow."}}"#
        let result: Result<MascotMailboxClient.Inbox, MascotMailboxClient.Failure> =
            MascotMailboxClient.decode(Data(json.utf8), status: 429)
        XCTAssertEqual(result, .failure(.init(message: "Daily visit limit reached. Try again tomorrow.")))
    }

    func testAddressContactAndSendThroughTheLocalMCP() async throws {
        let host = FakeMaskoMCPHost()
        let toolbox = MaskoMCPToolbox(host: host)

        let setRaw = await toolbox.call(name: "set_address", arguments: ["handle": "@Sam", "name": "Sam"], clientName: nil)
        let set = try XCTUnwrap(setRaw)
        XCTAssertFalse(set.isError)
        XCTAssertEqual(host.visitAddress, "sam")

        let refusedRaw = await toolbox.call(name: "send_visit", arguments: ["to": "alice", "message": "hi"], clientName: nil)
        XCTAssertTrue(try XCTUnwrap(refusedRaw).isError)

        _ = await toolbox.call(name: "add_contact", arguments: ["address": "alice"], clientName: nil)
        let sentRaw = await toolbox.call(name: "send_visit", arguments: ["to": "alice", "message": "Lunch at 1?"], clientName: nil)
        let sent = try XCTUnwrap(sentRaw)
        XCTAssertFalse(sent.isError, sent.text)
        XCTAssertEqual(host.sentVisits.first?.message, "Lunch at 1?")
    }
}
