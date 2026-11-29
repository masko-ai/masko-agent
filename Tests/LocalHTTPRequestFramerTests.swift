import Foundation
import XCTest
@testable import masko

/// Pins the request limits of the loopback server: no unbounded bodies, no
/// crash on a negative `Content-Length`, exact method and path parsing, and
/// the browser and DNS-rebinding refusals.
final class LocalHTTPRequestFramerTests: XCTestCase {
    private func frame(_ text: String, limits: LocalHTTPRequestFramer.Limits = .standard) -> LocalHTTPRequestFramer.Result {
        LocalHTTPRequestFramer.frame(Data(text.utf8), limits: limits)
    }

    private func rejectStatus(_ result: LocalHTTPRequestFramer.Result) -> String? {
        if case .reject(let status, _) = result { return status }
        return nil
    }

    func testCompletePostReturnsExactBody() throws {
        let result = frame("POST /hook HTTP/1.1\r\nHost: 127.0.0.1:49152\r\nContent-Length: 2\r\n\r\n{}")
        guard case .complete(let request) = result else { return XCTFail("expected complete, got \(result)") }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/hook")
        XCTAssertEqual(request.body, Data("{}".utf8))
        XCTAssertEqual(request.header("HOST"), "127.0.0.1:49152")
    }

    func testBodyStopsAtContentLength() throws {
        let result = frame("POST /hook HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}extra")
        guard case .complete(let request) = result else { return XCTFail("expected complete") }
        XCTAssertEqual(request.body, Data("{}".utf8))
    }

    func testPartialBodyNeedsMore() {
        XCTAssertEqual(frame("POST /hook HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}"), .needMore)
        XCTAssertEqual(frame("POST /hook HTTP/1.1\r\nContent-Len"), .needMore)
    }

    func testNegativeContentLengthIsRejectedNotCrashing() {
        // 0.40.1 trapped in Data.prefix(-1) on exactly this request.
        XCTAssertEqual(rejectStatus(frame("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\nx")), "400 Bad Request")
    }

    func testNonNumericAndSignedContentLengthAreRejected() {
        for value in ["abc", "+5", "0x10", "1 2", "", "99999999999999999999"] {
            XCTAssertEqual(
                rejectStatus(frame("POST /hook HTTP/1.1\r\nContent-Length: \(value)\r\n\r\n")),
                "400 Bad Request",
                "Content-Length: \(value)"
            )
        }
    }

    func testDuplicateContentLengthIsRejected() {
        XCTAssertEqual(
            rejectStatus(frame("POST /hook HTTP/1.1\r\nContent-Length: 2\r\ncontent-length: 2\r\n\r\n{}")),
            "400 Bad Request"
        )
    }

    func testPostWithoutContentLengthIsRejected() {
        XCTAssertEqual(rejectStatus(frame("POST /hook HTTP/1.1\r\nHost: localhost\r\n\r\n")), "411 Length Required")
    }

    func testGetWithoutContentLengthIsComplete() {
        guard case .complete(let request) = frame("GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n") else {
            return XCTFail("expected complete")
        }
        XCTAssertEqual(request.path, "/health")
        XCTAssertTrue(request.body.isEmpty)
    }

    func testOversizedBodyIsRejectedBeforeItArrives() {
        var limits = LocalHTTPRequestFramer.Limits.standard
        limits.maxBodyBytes = 100
        XCTAssertEqual(
            rejectStatus(frame("POST /hook HTTP/1.1\r\nContent-Length: 101\r\n\r\n", limits: limits)),
            "413 Content Too Large"
        )
        XCTAssertEqual(
            rejectStatus(frame("POST /hook HTTP/1.1\r\nContent-Length: \(16 * 1_024 * 1_024 + 1)\r\n\r\n")),
            "413 Content Too Large"
        )
    }

    func testStandardLimitAcceptsLargeHookPayloads() {
        // Write and Edit tool inputs make legitimate hook bodies megabytes big.
        XCTAssertEqual(frame("POST /hook HTTP/1.1\r\nContent-Length: \(8 * 1_024 * 1_024)\r\n\r\n"), .needMore)
    }

    func testOversizedHeadersAreRejected() {
        var limits = LocalHTTPRequestFramer.Limits.standard
        limits.maxHeaderBytes = 64
        let longHeader = "POST /hook HTTP/1.1\r\nX-Pad: \(String(repeating: "a", count: 100))"
        XCTAssertEqual(rejectStatus(frame(longHeader, limits: limits)), "431 Request Header Fields Too Large")
        XCTAssertEqual(
            rejectStatus(frame(longHeader + "\r\n\r\n", limits: limits)),
            "431 Request Header Fields Too Large"
        )
    }

    func testChunkedBodiesAreRejected() {
        XCTAssertEqual(
            rejectStatus(frame("POST /hook HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n")),
            "501 Not Implemented"
        )
    }

    func testMalformedRequestLinesAreRejected() {
        for line in ["POST /hook", "POST  /hook HTTP/1.1", "post /hook HTTP/1.1", "POST hook HTTP/1.1", "POST /hook HTTP/2"] {
            XCTAssertEqual(
                rejectStatus(frame("\(line)\r\nContent-Length: 0\r\n\r\n")),
                "400 Bad Request",
                line
            )
        }
    }

    func testPathIsExactSoLookalikesDoNotMatch() {
        guard case .complete(let request) = frame("POST /hookXYZ HTTP/1.1\r\nContent-Length: 0\r\n\r\n") else {
            return XCTFail("expected complete")
        }
        XCTAssertNotEqual(request.path, "/hook")
    }

    // MARK: - Origin policy

    private func request(headers: [String]) throws -> LocalHTTPRequest {
        let head = (["POST /hook HTTP/1.1"] + headers + ["Content-Length: 0"]).joined(separator: "\r\n")
        guard case .complete(let request) = frame(head + "\r\n\r\n") else {
            throw XCTSkip("could not frame")
        }
        return request
    }

    func testLoopbackHostsAreAllowed() throws {
        for host in ["127.0.0.1:49152", "localhost:49153", "LOCALHOST", "[::1]:49152", "127.0.0.1"] {
            XCTAssertEqual(LocalHTTPRequestOriginPolicy.evaluate(try request(headers: ["Host: \(host)"])), .allowed, host)
        }
        XCTAssertEqual(LocalHTTPRequestOriginPolicy.evaluate(try request(headers: [])), .allowed)
    }

    func testRebindingHostIsRefused() throws {
        for host in ["evil.example:49152", "127.0.0.1.evil.example", "localhost:abc", "127.0.0.2:49152", "[::1]x"] {
            XCTAssertEqual(
                LocalHTTPRequestOriginPolicy.evaluate(try request(headers: ["Host: \(host)"])),
                .reject(status: "421 Misdirected Request", reason: "Host must be loopback"),
                host
            )
        }
    }

    func testBrowserRequestsAreRefusedWithoutUsing403() throws {
        for header in ["Origin: https://evil.example", "Origin: null", "Sec-Fetch-Site: cross-site"] {
            let verdict = LocalHTTPRequestOriginPolicy.evaluate(try request(headers: ["Host: 127.0.0.1:49152", header]))
            guard case .reject(let status, _) = verdict else { return XCTFail("\(header) must be refused") }
            // hook-sender reads 403 as the person's deny answer.
            XCTAssertFalse(status.hasPrefix("403"), header)
        }
    }

    func testNodeFetchHeadersAreAllowed() throws {
        // What Node's fetch sends for the OpenCode plugin (captured locally).
        let verdict = LocalHTTPRequestOriginPolicy.evaluate(try request(headers: [
            "host: 127.0.0.1:49152",
            "accept: */*",
            "accept-language: *",
            "sec-fetch-mode: cors",
            "user-agent: node",
        ]))
        XCTAssertEqual(verdict, .allowed)
    }
}
