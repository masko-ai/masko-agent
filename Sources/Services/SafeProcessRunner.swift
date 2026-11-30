import Foundation

/// Runs short local commands without letting stdout pipes or hung CLIs block
/// app startup or view navigation. Intended for user-installed tool probes and
/// install actions, never for long-running agents.
enum SafeProcessRunner {
    struct Result {
        let stdout: String
        let stderr: String
        let terminationStatus: Int32
        let duration: TimeInterval

        var succeeded: Bool { terminationStatus == 0 }
    }

    enum Failure: Error, LocalizedError {
        case notExecutable(String)
        case launchFailed(String)
        case timedOut(executable: String, timeout: TimeInterval)

        var errorDescription: String? {
            switch self {
            case .notExecutable(let path):
                return "Command is not executable: \(path)"
            case .launchFailed(let message):
                return "Command failed to launch: \(message)"
            case .timedOut(let executable, let timeout):
                return "\(executable) did not finish within \(String(format: "%.1f", timeout))s"
            }
        }
    }

    static func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        maxOutputBytes: Int = 64 * 1024
    ) throws -> Result {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw Failure.notExecutable(executablePath)
        }

        let id = UUID().uuidString
        let tmp = FileManager.default.temporaryDirectory
        let stdoutURL = tmp.appendingPathComponent("masko-process-\(id)-stdout.txt")
        let stderrURL = tmp.appendingPathComponent("masko-process-\(id)-stderr.txt")
        guard FileManager.default.createFile(atPath: stdoutURL.path, contents: nil),
              FileManager.default.createFile(atPath: stderrURL.path, contents: nil),
              let stdoutHandle = try? FileHandle(forWritingTo: stdoutURL),
              let stderrHandle = try? FileHandle(forWritingTo: stderrURL) else {
            throw Failure.launchFailed("Could not create temporary output files.")
        }
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            try? FileManager.default.removeItem(at: stdoutURL)
            try? FileManager.default.removeItem(at: stderrURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        let start = Date()
        do {
            try process.run()
        } catch {
            throw Failure.launchFailed(error.localizedDescription)
        }

        guard waitForExit(process, timeout: timeout) else {
            process.terminate()
            // A child that ignores SIGTERM would outlive the call.
            if !waitForExit(process, timeout: 0.2) {
                kill(process.processIdentifier, SIGKILL)
                _ = waitForExit(process, timeout: 0.2)
            }
            throw Failure.timedOut(executable: executablePath, timeout: timeout)
        }

        stdoutHandle.synchronizeFile()
        stderrHandle.synchronizeFile()
        return Result(
            stdout: readOutput(at: stdoutURL, maxBytes: maxOutputBytes),
            stderr: readOutput(at: stderrURL, maxBytes: maxOutputBytes),
            terminationStatus: process.terminationStatus,
            duration: Date().timeIntervalSince(start)
        )
    }

    @discardableResult
    private static func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return !process.isRunning
    }

    private static func readOutput(at url: URL, maxBytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: maxBytes)
        return String(data: data, encoding: .utf8) ?? ""
    }
}
