import Foundation

/// The answer path of an `ask` question card: the card is a normal
/// AskUserQuestion interaction (the one Hermes questions use), and this
/// transport hands its answer back to the waiting tool call instead of an
/// HTTP connection.
///
/// Exactly one outcome is ever delivered: the answer, the person closing
/// the card, the timeout, or the agent cancelling the call. The timeout and
/// the cancel take the card away through the remote-close path, the same
/// way a Hermes question goes away when Hermes stops waiting.
final class MaskoMCPQuestionTransport: ResponseTransport {
    let capabilities: Set<ResponseCapability> = [.textInput, .updatedInput]

    private let question: String
    private let reply = ReplyOnce()
    private let lock = NSLock()
    private var outcome: MaskoMCPAskResult?
    private var waiter: CheckedContinuation<MaskoMCPAskResult, Never>?

    init(question: String) {
        self.question = question
    }

    var isAlive: Bool { reply.isAlive }

    /// Suspends until the one outcome, or returns it when it came first.
    func waitForOutcome() async -> MaskoMCPAskResult {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(returning: outcome)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Ends the question without an answer and takes the card away.
    func expire(_ result: MaskoMCPAskResult = .noAnswer) {
        reply.closeFromRemote(onMainQueue: true)
        deliver(result)
    }

    /// Called when the interaction ended in Control without reaching this
    /// transport (for example the card could not be shown): the call must
    /// not wait for a timeout.
    func finishIfPending() {
        _ = reply.resolve()
        deliver(.dismissed)
    }

    // MARK: - ResponseTransport

    func sendDecision(_ decision: PermissionDecision) {
        guard reply.resolve() else { return }
        deliver(.dismissed)
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        guard reply.resolve() else { return }
        if let answer = Self.answer(from: updatedInput, question: question) {
            deliver(.answered(answer))
        } else {
            deliver(.dismissed)
        }
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        guard reply.resolve() else { return }
        deliver(.dismissed)
    }

    func cancel() {
        guard reply.resolve() else { return }
        deliver(.dismissed)
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        _ = reply.onRemoteClose(handler)
    }

    /// The person's answer: the answer for this question, else the only
    /// answer given, else typed feedback. Pure.
    static func answer(from updatedInput: [String: Any], question: String) -> String? {
        if let answer = HermesQuestionTransport.answer(from: updatedInput, question: question) {
            return answer
        }
        if let answers = updatedInput["answers"] as? [String: String], answers.count == 1,
           let only = answers.values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !only.isEmpty {
            return only
        }
        if let feedback = (updatedInput["userFeedback"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !feedback.isEmpty {
            return feedback
        }
        return nil
    }

    private func deliver(_ result: MaskoMCPAskResult) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = result
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(returning: result)
    }
}
