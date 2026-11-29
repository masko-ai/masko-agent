import Foundation

/// What every local client needs before ``LocalServer`` starts: the token
/// file and a hook-sender that sends the token.
///
/// `/hook` requires the token since 0.40.2. A Mac updating from 0.40.1 has
/// an older hook-sender in `~/.masko-agent/hooks/` and maybe no token
/// file, so both are put in place at every launch, before the server
/// listens. Nothing else is needed from the person.
///
/// Performance: one token file check or write and one comparison of the
/// two hook-sender binaries per launch, off the main thread.
enum LocalAgentLink {
    struct Outcome: Equatable {
        var tokenFileError: String?
        var hookSenderError: String?
    }

    @discardableResult
    static func prepareForLaunch() -> Outcome {
        var outcome = Outcome()
        do {
            try HTTPTokenFile.writeCurrent()
        } catch {
            outcome.tokenFileError = error.localizedDescription
            print("[masko-agent] Could not write the local API token file: \(error)")
        }
        do {
            try HookInstaller.ensureBinaryExists()
        } catch {
            outcome.hookSenderError = error.localizedDescription
            print("[masko-agent] Could not refresh hook-sender: \(error)")
        }
        return outcome
    }
}
