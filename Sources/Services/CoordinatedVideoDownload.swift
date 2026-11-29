import Foundation

enum VideoDownloadPriority: Sendable, Equatable {
    case foreground
    case background
}

struct VideoDownloadResponse: Sendable {
    let statusCode: Int?
    let fileURL: URL
}

protocol VideoDownloading: Sendable {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (_ receivedBytes: Int64, _ expectedBytes: Int64?) -> Void
    ) async throws -> VideoDownloadResponse
}

final class URLSessionVideoDownloader: VideoDownloading, @unchecked Sendable {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (_ receivedBytes: Int64, _ expectedBytes: Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let operation = VideoDownloadOperation(stagingURL: stagingURL, progress: progress)
        return try await operation.start(request: request)
    }
}

private final class VideoDownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let stagingURL: URL
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<VideoDownloadResponse, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var didStageFile = false
    private var didFinish = false
    private var lastProgressUpdateTime: TimeInterval = 0

    init(
        stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) {
        self.stagingURL = stagingURL
        self.progress = progress
    }

    func start(request: URLRequest) async throws -> VideoDownloadResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let reachedEnd = expected.map { totalBytesWritten >= $0 } ?? false
        let shouldReport = reachedEnd || now - lastProgressUpdateTime >= 0.15
        if shouldReport {
            lastProgressUpdateTime = now
        }
        lock.unlock()
        if shouldReport {
            progress(totalBytesWritten, expected)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            try? FileManager.default.removeItem(at: stagingURL)
            try FileManager.default.moveItem(at: location, to: stagingURL)
            lock.lock()
            didStageFile = true
            lock.unlock()
        } catch {
            finish(.failure(error), response: downloadTask.response)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(.failure(error), response: task.response)
            return
        }

        lock.lock()
        let staged = didStageFile
        lock.unlock()
        guard staged else {
            finish(
                .failure(URLError(.cannotCreateFile)),
                response: task.response
            )
            return
        }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        finish(
            .success(VideoDownloadResponse(statusCode: statusCode, fileURL: stagingURL)),
            response: task.response
        )
    }

    private func cancel() {
        lock.lock()
        let task = task
        lock.unlock()
        task?.cancel()
    }

    private func finish(
        _ result: Result<VideoDownloadResponse, Error>,
        response: URLResponse?
    ) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        let continuation = continuation
        self.continuation = nil
        let session = session
        self.session = nil
        self.task = nil
        lock.unlock()

        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }
}

enum CoordinatedVideoDownloadOutcome: Sendable {
    case cached(URL)
    case downloaded(URL)
    case expiredCredentials
    case retryableFailure
    case failed
    case cancelled
}

actor VideoDownloadCoordinator {
    typealias Progress = @Sendable (VideoPreparationProgress) -> Void
    typealias Operation = @Sendable (
        _ effectivePriority: VideoDownloadPriority,
        _ queueWaitMilliseconds: Int,
        _ progress: @escaping Progress
    ) async -> CoordinatedVideoDownloadOutcome

    private enum FlightState {
        case queued
        case running(VideoDownloadPriority)
    }

    private struct Waiter {
        let continuation: CheckedContinuation<CoordinatedVideoDownloadOutcome, Never>
        let progress: Progress
    }

    private struct Flight {
        let operationID: String
        var priority: VideoDownloadPriority
        let sequence: UInt64
        let queuedAtUptime: TimeInterval
        var state: FlightState
        let operation: Operation
        let onPromoted: @Sendable () -> Void
        var waiters: [UUID: Waiter]
        var latestProgress: VideoPreparationProgress
        var task: Task<Void, Never>?
    }

    private let globalLimit: Int
    private let backgroundLimit: Int
    private var flights: [String: Flight] = [:]
    private var nextSequence: UInt64 = 0
    private var runningCount = 0
    private var runningBackgroundCount = 0

    init(globalLimit: Int = 3, backgroundLimit: Int = 2) {
        self.globalLimit = max(1, globalLimit)
        self.backgroundLimit = max(1, min(backgroundLimit, self.globalLimit))
    }

    func run(
        key: String,
        priority: VideoDownloadPriority,
        operationID: String = UUID().uuidString,
        progress: @escaping Progress,
        onQueued: @escaping @Sendable () -> Void = {},
        onJoined: @escaping @Sendable (_ flightOperationID: String) -> Void = { _ in },
        onPromoted: @escaping @Sendable () -> Void = {},
        operation: @escaping Operation
    ) async -> CoordinatedVideoDownloadOutcome {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await waitForFlight(
                key: key,
                waiterID: waiterID,
                priority: priority,
                operationID: operationID,
                progress: progress,
                onQueued: onQueued,
                onJoined: onJoined,
                onPromoted: onPromoted,
                operation: operation
            )
        } onCancel: {
            Task { await self.cancelWaiter(key: key, waiterID: waiterID) }
        }
    }

    private func broadcast(key: String, progress: VideoPreparationProgress) {
        guard var flight = flights[key] else { return }
        flight.latestProgress = progress
        flights[key] = flight
        for waiter in flight.waiters.values {
            waiter.progress(progress)
        }
    }

    private func waitForFlight(
        key: String,
        waiterID: UUID,
        priority: VideoDownloadPriority,
        operationID: String,
        progress: @escaping Progress,
        onQueued: @escaping @Sendable () -> Void,
        onJoined: @escaping @Sendable (_ flightOperationID: String) -> Void,
        onPromoted: @escaping @Sendable () -> Void,
        operation: @escaping Operation
    ) async -> CoordinatedVideoDownloadOutcome {
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled else {
                continuation.resume(returning: .cancelled)
                return
            }

            let waiter = Waiter(continuation: continuation, progress: progress)
            if var flight = flights[key] {
                flight.waiters[waiterID] = waiter
                progress(flight.latestProgress)
                onJoined(flight.operationID)
                if priority == .foreground,
                   flight.priority == .background,
                   case .queued = flight.state {
                    flight.priority = .foreground
                    flight.onPromoted()
                }
                flights[key] = flight
            } else {
                nextSequence &+= 1
                progress(.queued)
                onQueued()
                flights[key] = Flight(
                    operationID: operationID,
                    priority: priority,
                    sequence: nextSequence,
                    queuedAtUptime: ProcessInfo.processInfo.systemUptime,
                    state: .queued,
                    operation: operation,
                    onPromoted: onPromoted,
                    waiters: [waiterID: waiter],
                    latestProgress: .queued,
                    task: nil
                )
            }
            scheduleAvailableFlights()
        }
    }

    private func cancelWaiter(key: String, waiterID: UUID) {
        guard var flight = flights[key],
              let waiter = flight.waiters.removeValue(forKey: waiterID) else {
            return
        }
        waiter.continuation.resume(returning: .cancelled)

        guard flight.waiters.isEmpty else {
            flights[key] = flight
            return
        }

        switch flight.state {
        case .queued:
            flights[key] = nil
            scheduleAvailableFlights()
        case .running:
            flights[key] = flight
            flight.task?.cancel()
        }
    }

    private func scheduleAvailableFlights() {
        while runningCount < globalLimit {
            guard let key = nextRunnableKey(), var flight = flights[key] else { return }
            let effectivePriority = flight.priority
            let queueWaitMilliseconds = max(
                0,
                Int((ProcessInfo.processInfo.systemUptime - flight.queuedAtUptime) * 1_000)
            )
            flight.state = .running(effectivePriority)
            runningCount += 1
            if effectivePriority == .background {
                runningBackgroundCount += 1
            }

            let operation = flight.operation
            let coordinator = self
            flight.task = Task {
                let result = await operation(
                    effectivePriority,
                    queueWaitMilliseconds
                ) { update in
                    Task { await coordinator.broadcast(key: key, progress: update) }
                }
                await coordinator.finish(
                    key: key,
                    priority: effectivePriority,
                    result: result
                )
            }
            flights[key] = flight
        }
    }

    private func nextRunnableKey() -> String? {
        let foreground = flights
            .filter { _, flight in
                flight.priority == .foreground && isQueued(flight.state)
            }
            .min { $0.value.sequence < $1.value.sequence }
            .map(\.key)
        if let foreground {
            return foreground
        }

        guard runningBackgroundCount < backgroundLimit else { return nil }
        return flights
            .filter { _, flight in
                flight.priority == .background && isQueued(flight.state)
            }
            .min { $0.value.sequence < $1.value.sequence }
            .map(\.key)
    }

    private func finish(
        key: String,
        priority: VideoDownloadPriority,
        result: CoordinatedVideoDownloadOutcome
    ) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        runningCount = max(0, runningCount - 1)
        if priority == .background {
            runningBackgroundCount = max(0, runningBackgroundCount - 1)
        }
        for waiter in flight.waiters.values {
            waiter.continuation.resume(returning: result)
        }
        scheduleAvailableFlights()
    }

    private func isQueued(_ state: FlightState) -> Bool {
        if case .queued = state { return true }
        return false
    }
}
