import Foundation

/// Serial off-main-thread worker with lock-protected generation tickets.
///
/// Superseded suggestion queries are skipped before running and dropped before publishing,
/// ensuring synchronous dictionary/lexicon queries never block touch handling on the main thread.
public final class SuggestionWorker: @unchecked Sendable {
    public enum Execution: Sendable {
        case background
        case immediate
    }

    public let queue: DispatchQueue
    public let execution: Execution
    private let lock = NSLock()
    private var generation: UInt64 = 0

    public init(
        label: String = "com.akshatksharma.keyboard2.suggestions",
        execution: Execution = .background
    ) {
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.execution = execution
    }

    @discardableResult
    public func invalidate() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    public func isCurrent(_ ticket: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == ticket
    }

    @MainActor
    public func submit<T: Sendable>(
        _ work: @escaping @Sendable () -> T,
        completion: @escaping @MainActor @Sendable (T) -> Void
    ) {
        let ticket = invalidate()
        if execution == .immediate {
            completion(work())
            return
        }
        queue.async { [self] in
            guard isCurrent(ticket) else { return }
            let result = work()
            guard isCurrent(ticket) else { return }
            DispatchQueue.main.async { [self] in
                MainActor.assumeIsolated {
                    guard isCurrent(ticket) else { return }
                    completion(result)
                }
            }
        }
    }
}
