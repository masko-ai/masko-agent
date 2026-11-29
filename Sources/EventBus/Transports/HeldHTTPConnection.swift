import Foundation
import Network

/// An HTTP request the agent holds open until Masko answers: sends the one
/// response, then closes, and reports when the agent side goes away.
struct HeldHTTPConnection {
    let connection: NWConnection

    /// Sends `body` with `status` (for example "200 OK"), then closes.
    func send(
        status: String = "200 OK",
        contentType: String? = "application/json",
        extraHeaders: [String] = [],
        body: Data
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        if let contentType { header += "Content-Type: \(contentType)\r\n" }
        header += "Content-Length: \(body.count)\r\nConnection: close\r\n"
        for line in extraHeaders { header += "\(line)\r\n" }
        header += "\r\n"
        var response = Data(header.utf8)
        response.append(body)
        let connection = connection
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Sends `object` as JSON, or just closes when it cannot be encoded.
    func sendJSON(status: String = "200 OK", _ object: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: object) else {
            connection.cancel()
            return
        }
        send(status: status, body: body)
    }

    /// Replies 200 with an empty body, so a hook command writes nothing.
    func sendEmpty200() {
        send(contentType: nil, body: Data())
    }

    /// Calls `onClose` from the network queue when the connection fails, is
    /// cancelled, or the agent closes its side. It can be called more than
    /// once; callers guard with their own reply-once state.
    func monitorClose(onClose: @escaping () -> Void) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .cancelled, .failed:
                onClose()
            default:
                break
            }
        }
        receiveUntilClosed(onClose)
    }

    private func receiveUntilClosed(_ onClose: @escaping () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
            if isComplete || error != nil {
                onClose()
            } else {
                receiveUntilClosed(onClose)
            }
        }
    }
}
