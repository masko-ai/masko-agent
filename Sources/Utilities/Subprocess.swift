import Foundation

/// Runs a short system command (ps, lsof, pgrep, osascript) and waits for it.
enum Subprocess {
    /// The command's stdout, or nil when it cannot launch or exits non-zero.
    static func output(_ launchPath: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read before waiting: a command that fills the pipe buffer (lsof can)
        // would otherwise block forever on its write.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
