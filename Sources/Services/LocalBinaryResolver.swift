import Foundation

enum LocalBinaryResolver {
    static func resolve(_ name: String, explicitPaths: [String] = []) -> String? {
        for path in explicitPaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }

        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let defaultDirs = [
            "\(NSHomeDirectory())/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ]
        var seen = Set<String>()
        let dirs = envPath
            .split(separator: ":")
            .map(String.init) + defaultDirs

        for dir in dirs where seen.insert(dir).inserted {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
