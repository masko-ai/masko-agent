import Foundation
import MCPBridgeCore

// masko-agent-mcp: the local Masko MCP for agents that speak MCP over
// stdio. Each stdin line is one JSON-RPC message; it is POSTed to the
// running Masko Agent at http://127.0.0.1:<port>/mcp with the local key,
// and the reply is written to stdout as one line. Masko Agent installs this
// binary at ~/.masko-agent/bin/masko-agent-mcp and adds it to each
// connected agent's MCP config.
//
// Messages are forwarded in parallel, so a `ping` is answered while an
// `ask` waits for the person. Port and key are read again for every
// message: the app may restart (new key, maybe a new port) while the agent
// keeps this process running.

let home = NSHomeDirectory()
let environment = ProcessInfo.processInfo.environment

let stdoutQueue = DispatchQueue(label: "masko-agent-mcp.stdout")
let inFlight = DispatchGroup()
let stateLock = NSLock()
var clientName: String?

func write(_ reply: Data) {
    let line = MCPBridgeCore.outputLine(reply)
    stdoutQueue.sync {
        FileHandle.standardOutput.write(line)
    }
}

let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    // Loopback only: never through a proxy.
    configuration.connectionProxyDictionary = [:]
    // `ask` waits up to 600 s for the person.
    configuration.timeoutIntervalForRequest = 660
    configuration.timeoutIntervalForResource = 660
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
}()

enum PostResult {
    case answered(status: Int, body: Data?)
    case failed(MCPBridgeCore.Failure)
}

/// One synchronous POST. Runs on a background queue, never the stdin loop.
func post(_ message: Data) -> PostResult {
    guard let port = MCPBridgeCore.readPort(atPath: MCPBridgeCore.portFilePath(home: home)),
          let url = URL(string: "http://127.0.0.1:\(port)/mcp") else {
        return .failed(.notRunning)
    }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = message
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    if let token = MCPBridgeCore.readToken(
        environment: environment,
        atPath: MCPBridgeCore.tokenFilePath(home: home)
    ) {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    stateLock.lock()
    let name = clientName
    stateLock.unlock()
    if let name {
        request.setValue(name, forHTTPHeaderField: MCPBridgeCore.clientHeader)
    }

    let done = DispatchSemaphore(value: 0)
    var result = PostResult.failed(.transport("no answer"))
    session.dataTask(with: request) { data, response, error in
        if let error = error as? URLError,
           [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet].contains(error.code) {
            result = .failed(.notRunning)
        } else if let error {
            result = .failed(.transport(error.localizedDescription))
        } else if let http = response as? HTTPURLResponse {
            result = .answered(status: http.statusCode, body: data)
        }
        done.signal()
    }.resume()
    done.wait()
    return result
}

/// Forwards one message; when the app is not reachable, waits a little in
/// case it is starting (the agent often starts with the Mac), then answers
/// with the error that tells the agent to open Masko Agent.
func forward(_ message: Data) {
    var result = post(message)
    var attempts = 0
    while case .failed(.notRunning) = result, attempts < 6 {
        attempts += 1
        usleep(500_000)
        result = post(message)
    }
    let reply: Data?
    switch result {
    case let .answered(status, body):
        reply = MCPBridgeCore.reply(for: message, status: status, body: body)
    case let .failed(failure):
        reply = MCPBridgeCore.failureReply(for: message, failure: failure)
    }
    if let reply { write(reply) }
}

// The agent closing stdin ends the bridge; SIGPIPE on a closed stdout must
// not crash it mid-reply.
signal(SIGPIPE, SIG_IGN)

var buffer = Data()
while true {
    let chunk = FileHandle.standardInput.availableData
    if chunk.isEmpty { break }
    buffer.append(chunk)
    for message in MCPBridgeCore.takeMessages(from: &buffer) {
        if let name = MCPBridgeCore.clientName(fromInitialize: message) {
            stateLock.lock()
            clientName = name
            stateLock.unlock()
        }
        inFlight.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            forward(message)
            inFlight.leave()
        }
    }
}
// A last line without a newline still counts.
if !buffer.isEmpty {
    buffer.append(0x0A)
    for message in MCPBridgeCore.takeMessages(from: &buffer) {
        forward(message)
    }
}
inFlight.wait()
exit(0)
