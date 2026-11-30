import Foundation

/// One parsed request on ``LocalServer``'s loopback port.
struct LocalHTTPRequest: Equatable {
    let method: String
    /// The request target exactly as sent, for example `/hook`.
    let path: String
    let version: String
    /// Header block without the request line, joined by CRLF. Kept for the
    /// route handlers that read headers themselves.
    let headerBlock: String
    /// Header names lowercased, in arrival order.
    let headers: [(name: String, value: String)]
    let body: Data

    /// First value of a header, matched without case.
    func header(_ name: String) -> String? {
        let key = name.lowercased()
        return headers.first { $0.name == key }?.value
    }

    var requestLine: String { "\(method) \(path) \(version)" }

    static func == (lhs: LocalHTTPRequest, rhs: LocalHTTPRequest) -> Bool {
        lhs.method == rhs.method
            && lhs.path == rhs.path
            && lhs.version == rhs.version
            && lhs.headerBlock == rhs.headerBlock
            && lhs.body == rhs.body
    }
}

/// Incremental framing of loopback HTTP/1.1 requests with hard limits.
///
/// Why limits: before them any local process or website could stream an
/// unbounded body into memory, hold connections open forever, or crash the
/// app with `Content-Length: -1`.
///
/// Performance: one scan for the header terminator per received chunk and
/// one header parse per request; sub-millisecond for real hook payloads.
enum LocalHTTPRequestFramer {
    struct Limits: Equatable {
        /// Request line plus headers.
        var maxHeaderBytes: Int = 16 * 1_024
        /// Hook payloads for large Write and Edit tool inputs reach several
        /// megabytes, so stay well above that.
        var maxBodyBytes: Int = 16 * 1_024 * 1_024

        static let standard = Limits()
    }

    enum Result: Equatable {
        /// Keep reading.
        case needMore
        case complete(LocalHTTPRequest)
        /// Answer with `status` and close.
        case reject(status: String, reason: String)
    }

    static func frame(_ data: Data, limits: Limits = .standard) -> Result {
        guard let headerEnd = data.range(of: Data([13, 10, 13, 10])) else {
            // The terminator may already have started in the last 3 bytes, and
            // the headers before it can still fit: refusing those bytes now
            // would let the next chunk change the verdict (invariant I21).
            if data.count > limits.maxHeaderBytes + 3 {
                return .reject(status: "431 Request Header Fields Too Large", reason: "Headers too large")
            }
            return .needMore
        }
        let headerLength = headerEnd.lowerBound - data.startIndex
        guard headerLength <= limits.maxHeaderBytes else {
            return .reject(status: "431 Request Header Fields Too Large", reason: "Headers too large")
        }
        guard let head = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .reject(status: "400 Bad Request", reason: "Headers are not UTF-8")
        }

        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst()
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0.isASCII && $0.isUppercase }),
              parts[1].hasPrefix("/"),
              parts[2].hasPrefix("HTTP/1.") else {
            return .reject(status: "400 Bad Request", reason: "Malformed request line")
        }

        var headers: [(name: String, value: String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else {
                return .reject(status: "400 Bad Request", reason: "Malformed header")
            }
            let name = line[..<colon]
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t") else {
                return .reject(status: "400 Bad Request", reason: "Malformed header")
            }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.append((name.lowercased(), value))
        }

        let method = String(parts[0])
        if headers.contains(where: { $0.name == "transfer-encoding" }) {
            return .reject(status: "501 Not Implemented", reason: "Transfer-Encoding is not supported")
        }

        let lengths = headers.filter { $0.name == "content-length" }.map(\.value)
        let contentLength: Int
        switch lengths.count {
        case 0:
            guard method != "POST" else {
                return .reject(status: "411 Length Required", reason: "Content-Length is required")
            }
            contentLength = 0
        case 1:
            let raw = lengths[0]
            // Digits only: rejects negative, signed, spaced and hex values.
            guard !raw.isEmpty, raw.count <= 12, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(raw) else {
                return .reject(status: "400 Bad Request", reason: "Invalid Content-Length")
            }
            contentLength = value
        default:
            return .reject(status: "400 Bad Request", reason: "Duplicate Content-Length")
        }
        guard contentLength <= limits.maxBodyBytes else {
            return .reject(status: "413 Content Too Large", reason: "Body too large")
        }

        let bodyStart = headerEnd.upperBound
        let available = data.endIndex - bodyStart
        guard available >= contentLength else { return .needMore }

        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        assert(body.count == contentLength, "framer body must be exactly Content-Length bytes")
        return .complete(LocalHTTPRequest(
            method: method,
            path: String(parts[1]),
            version: String(parts[2]),
            headerBlock: lines.joined(separator: "\r\n"),
            headers: headers,
            body: body
        ))
    }
}

/// Who may talk to ``LocalServer``: local programs, never web pages.
enum LocalHTTPRequestOriginPolicy {
    enum Verdict: Equatable {
        case allowed
        case reject(status: String, reason: String)
    }

    /// - A `Host` header must name loopback (`127.0.0.1`, `localhost` or
    ///   `[::1]`, any port). This blocks DNS rebinding, where a page on
    ///   `evil.example` resolves its own name to 127.0.0.1.
    /// - A request carrying `Origin` or `Sec-Fetch-Site` comes from a
    ///   browser, which local clients never are. curl (hook-sender) and
    ///   Python urllib (Hermes) send neither. Server-side fetch (the OpenCode
    ///   plugin) sends no `Origin`, but Node's fetch adds
    ///   `Sec-Fetch-Mode: cors`, so `Sec-Fetch-Mode` alone is allowed.
    ///
    /// Rejections never use 403: hook-sender reads 403 as the person's
    /// "deny" answer to a permission request.
    static func evaluate(_ request: LocalHTTPRequest) -> Verdict {
        if let host = request.header("host"), !isLoopbackHost(host) {
            return .reject(status: "421 Misdirected Request", reason: "Host must be loopback")
        }
        if request.header("origin") != nil || request.header("sec-fetch-site") != nil {
            return .reject(status: "400 Bad Request", reason: "Browser requests are not accepted")
        }
        return .allowed
    }

    static func isLoopbackHost(_ value: String) -> Bool {
        let host: Substring
        let lower = value.lowercased()
        if lower.hasPrefix("[") {
            guard let close = lower.firstIndex(of: "]") else { return false }
            host = lower[lower.startIndex...close]
            let rest = lower[lower.index(after: close)...]
            guard rest.isEmpty || isPortSuffix(rest) else { return false }
        } else if let colon = lower.firstIndex(of: ":") {
            host = lower[..<colon]
            guard isPortSuffix(lower[colon...]) else { return false }
        } else {
            host = lower[...]
        }
        return host == "127.0.0.1" || host == "localhost" || host == "[::1]"
    }

    private static func isPortSuffix(_ value: Substring) -> Bool {
        guard value.first == ":" else { return false }
        let digits = value.dropFirst()
        return !digits.isEmpty && digits.count <= 5 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
